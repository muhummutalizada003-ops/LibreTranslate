#!/system/bin/sh
# Simorgh engine: runs as uid 2000 (shell) or root. It never touches PUBG's files or memory.
# Usage: sh engine.sh start|stop|status|json|set KEY VALUE|compile|revert|log

DIR=$(cd "${0%/*}" && pwd)
case $DIR in
  # The installer wipes the plugin folder on update, so what revert needs lives beside it.
  */plugins/simorgh_pubg) RUN="${DIR%/plugins/*}/simorgh_pubg_data" ;;
  *) RUN="$DIR/run" ;;
esac
CONF="$RUN/config"
SESSION="$RUN/session.bak"   # settings to restore when the game closes
GAMEBAK="$RUN/game.bak"      # game mode to restore on revert
LOG="$RUN/log"
HISTORY="$RUN/history"
PIDFILE="$RUN/pid"
GAMES="com.tencent.ig com.pubg.krmobile com.pubg.imobile com.vng.pubgmobile com.rekoo.pubgm"
POLL=${SIMORGH_POLL:-5}
mkdir -p "$RUN"

log() {
  echo "$(date '+%m-%d %H:%M:%S') $*" >> "$LOG"
  if [ "$(wc -l < "$LOG")" -gt 300 ]; then
    tail -n 200 "$LOG" > "$LOG.tmp" && mv "$LOG.tmp" "$LOG"
  fi
}

# ---------- config ----------

get() { # KEY
  v=$(sed -n "s/^$1=//p" "$CONF" 2>/dev/null | tail -n 1)
  [ -n "$v" ] && { echo "$v"; return; }
  case $1 in
    refresh|saver) echo 1 ;;
    clean|dnd) echo 0 ;;
    scale) echo off ;;
    pkg) echo auto ;;
  esac
}

valid() { # KEY VALUE
  case "$1=$2" in
    refresh=[01]|saver=[01]|clean=[01]|dnd=[01]) return 0 ;;
    scale=off|scale=0.9|scale=0.8|scale=0.7|scale=0.6) return 0 ;;
    pkg=auto) return 0 ;;
    pkg=*) case " $GAMES " in *" $2 "*) return 0 ;; esac ;;
  esac
  return 1
}

set_conf() { # KEY VALUE
  valid "$1" "$2" || { echo "invalid setting: $1=$2" >&2; return 1; }
  if [ "$1" = scale ]; then apply_scale "$2" || return 1; fi
  { grep -v "^$1=" "$CONF" 2>/dev/null; echo "$1=$2"; } > "$CONF.tmp"
  mv "$CONF.tmp" "$CONF"
}

installed_games() {
  list=$(pm list packages 2>/dev/null)
  for g in $GAMES; do echo "$list" | grep -qxF "package:$g" && echo "$g"; done
}

game() {
  g=$(get pkg)
  [ "$g" = auto ] && g=$(installed_games | head -n 1)
  echo "$g"
}

# ---------- persistent: render scale through Android's own Game Mode ----------

apply_scale() { # off|0.x ; takes effect the next time the game starts
  pkg=$(game)
  [ -n "$pkg" ] || { echo "PUBG not found" >&2; return 1; }
  if [ "$1" = off ]; then revert_scale; return 0; fi
  if [ ! -f "$GAMEBAK" ]; then
    old=$(cmd game list-modes "$pkg" 2>/dev/null | sed -n 's/.*current mode: \([a-z]*\).*/\1/p')
    echo "$pkg ${old:-standard}" > "$GAMEBAK"
  fi
  cmd game set --downscale "$1" "$pkg" >/dev/null 2>&1
  cmd game mode custom "$pkg" >/dev/null 2>&1
  if cmd game list-configs "$pkg" 2>/dev/null | grep -qi "scaling[:=] *$1"; then
    log "render scale $1: OK"
  else
    log "render scale $1: rejected by this phone"
    revert_scale
    echo "render scale was not accepted by this phone" >&2
    return 1
  fi
}

revert_scale() {
  [ -f "$GAMEBAK" ] || return 0
  read -r pkg old < "$GAMEBAK"
  cmd game reset "$pkg" >/dev/null 2>&1
  case $old in
    standard|performance|battery) cmd game mode "$old" "$pkg" >/dev/null 2>&1 ;;
  esac
  rm -f "$GAMEBAK"
  log "render scale: restored"
}

# ---------- per session: applied when the game opens, restored when it closes ----------

tweak() { # NAMESPACE KEY VALUE : save the old value, write, read back
  old=$(settings get "$1" "$2" 2>/dev/null)
  [ "$old" = "$3" ] && return 0
  echo "$1 $2 ${old:-null}" >> "$SESSION"
  settings put "$1" "$2" "$3" >/dev/null 2>&1
  if [ "$(settings get "$1" "$2" 2>/dev/null)" = "$3" ]; then
    log "$2=$3 (was ${old:-null}): OK"
  else
    log "$2=$3: rejected"
  fi
}

restore_session() {
  [ -f "$SESSION" ] || return 0
  while read -r ns key old; do
    if [ "$ns" = dnd ]; then
      cmd notification set_dnd off >/dev/null 2>&1
    elif [ "$old" = null ]; then
      settings delete "$ns" "$key" >/dev/null 2>&1
    else
      settings put "$ns" "$key" "$old" >/dev/null 2>&1
    fi
  done < "$SESSION"
  rm -f "$SESSION"
  log "session settings restored"
}

battery_temp() { dumpsys battery 2>/dev/null | awk '$1=="temperature:"{print $2; exit}'; }
thermal_status() { dumpsys thermalservice 2>/dev/null | awk '/Thermal Status:/{print $3; exit}'; }

# Reads SurfaceFlinger's own frame statistics: "FPS FRAMES" of the game's busiest layer.
measured_fps() { # PKG
  dumpsys SurfaceFlinger --timestats -dump 2>/dev/null | awk -v p="$1" '
    /^layerName = /   { mine = index($0, p) > 0; frames = 0 }
    /^totalFrames = / { frames = $3 }
    /^averageFPS = /  { if (mine && frames > best) { best = frames; fps = $3 } }
    END { printf "%.1f %d\n", fps, best }'
}

begin_session() { # PKG
  : > "$SESSION"
  log "game opened: $1"
  if [ "$(get refresh)" = 1 ]; then
    tweak system peak_refresh_rate 120.0
    tweak system min_refresh_rate 120.0
  fi
  [ "$(get saver)" = 1 ] && tweak global low_power 0
  if [ "$(get dnd)" = 1 ] && [ "$(settings get global zen_mode 2>/dev/null)" = 0 ]; then
    echo "dnd zen_mode 0" >> "$SESSION"
    cmd notification set_dnd priority >/dev/null 2>&1
    log "do not disturb: on"
  fi
  if [ "$(get clean)" = 1 ]; then
    am kill-all >/dev/null 2>&1
    log "cached background apps closed"
  fi
  dumpsys SurfaceFlinger --timestats -clear -enable >/dev/null 2>&1
  started=$(date +%s); max_temp=0; max_thermal=0
  scale_used=$(get scale)
}

sample() {
  t=$(battery_temp); s=$(thermal_status)
  [ "${t:-0}" -gt "$max_temp" ] 2>/dev/null && max_temp=$t
  [ "${s:-0}" -gt "$max_thermal" ] 2>/dev/null && max_thermal=$s
}

end_session() { # PKG
  sample
  # Splits into $1=fps $2=frames.
  # shellcheck disable=SC2046
  set -- $(measured_fps "$1")
  dumpsys SurfaceFlinger --timestats -disable >/dev/null 2>&1
  restore_session
  now=$(date +%s)
  if [ "${2:-0}" -gt 0 ]; then
    echo "$now $((now - started)) $1 $2 $max_temp $max_thermal $scale_used" >> "$HISTORY"
    tail -n 20 "$HISTORY" > "$HISTORY.tmp" && mv "$HISTORY.tmp" "$HISTORY"
  fi
  log "game closed: average FPS ${1:-?}, battery max $((max_temp / 10))C, thermal level $max_thermal"
}

# ---------- daemon ----------

in_front() { # PKG : the cheap pidof check comes first, dumpsys only while the game is alive
  [ -n "$1" ] && pidof "$1" >/dev/null 2>&1 || return 1
  dumpsys activity activities 2>/dev/null |
    grep -E 'topResumedActivity|mResumedActivity|ResumedActivity:' | grep -qF " $1/"
}

daemon() {
  echo $$ > "$PIDFILE"
  playing=; misses=0; ticks=0
  trap 'if [ -n "$playing" ]; then end_session "$playing"; fi; rm -f "$PIDFILE"; exit 0' TERM INT HUP
  restore_session   # left over from a reboot or a killed daemon
  log "watcher started"
  pkg=$(game)
  while :; do
    if [ -z "$playing" ]; then
      ticks=$((ticks + 1))
      # The game or the chosen version can change while we wait.
      [ $((ticks % 6)) = 0 ] && pkg=$(game)
      if in_front "$pkg"; then playing=$pkg; misses=0; begin_session "$pkg"; fi
    elif in_front "$playing"; then
      misses=0; sample
    else
      # A quick look at another app must not end the session.
      misses=$((misses + 1))
      if [ "$misses" -ge 4 ]; then end_session "$playing"; playing=; fi
    fi
    # "wait" lets the trap run at once instead of after the sleep.
    sleep "$POLL" & wait $!
  done
}

running() {
  [ -f "$PIDFILE" ] || return 1
  p=$(cat "$PIDFILE")
  [ -n "$p" ] && tr '\0' ' ' 2>/dev/null < "/proc/$p/cmdline" | grep -q 'engine.sh daemon'
}

start() {
  running && { echo "already running"; return 0; }
  setsid sh "$DIR/engine.sh" daemon </dev/null >/dev/null 2>&1 &
  sleep 1
  running && echo "started" || { echo "failed to start" >&2; return 1; }
}

stop() {
  if running; then
    kill "$(cat "$PIDFILE")"
    n=0
    while running && [ "$n" -lt 8 ]; do sleep 1; n=$((n + 1)); done
    if running; then kill -9 "$(cat "$PIDFILE")"; fi
  fi
  rm -f "$PIDFILE"
  restore_session
  echo "stopped"
}

compile() { # takes minutes: run in the background, the result goes to the log
  pkg=$(game)
  [ -n "$pkg" ] || { echo "PUBG not found" >&2; return 1; }
  touch "$RUN/compiled"
  log "compiling $pkg: started"
  ( log "compiling $pkg: $(cmd package compile -m speed -f "$pkg" 2>&1 | tail -n 1)" ) </dev/null >/dev/null 2>&1 &
  echo "started"
}

revert() {
  stop
  revert_scale
  if [ -f "$RUN/compiled" ]; then
    pkg=$(game)
    [ -n "$pkg" ] && cmd package compile --reset "$pkg" >/dev/null 2>&1
    rm -f "$RUN/compiled"
  fi
  rm -f "$CONF"
  log "everything reverted"
  echo "reverted"
}

# ---------- output ----------

json() {
  running && on=true || on=false
  [ -s "$SESSION" ] && active=true || active=false
  mem=$(awk '/^MemTotal/{t=$2} /^MemAvailable/{a=$2} END{printf "%d,\"memTotal\":%d", a/1024, t/1024}' /proc/meminfo)
  cpus=
  for f in /sys/devices/system/cpu/cpu[0-9]*/cpufreq/scaling_cur_freq; do
    [ -r "$f" ] && c=$(cat "$f" 2>/dev/null) && [ -n "$c" ] && cpus="$cpus${cpus:+,}$((c / 1000))"
  done
  games=
  for g in $(installed_games); do games="$games${games:+,}\"$g\""; done
  hist=
  if [ -f "$HISTORY" ]; then
    hist=$(awk '{printf "%s{\"at\":%s,\"secs\":%s,\"fps\":%s,\"temp\":%s,\"thermal\":%s,\"scale\":\"%s\"}", (NR>1?",":""), $1,$2,$3,$5,$6,$7}' "$HISTORY")
  fi
  printf '{"running":%s,"session":%s,"temp":%d,"thermal":%d,"memFree":%s,"cpus":[%s],"games":[%s],' \
    "$on" "$active" "$(battery_temp)" "$(thermal_status)" "$mem" "$cpus" "$games"
  printf '"model":"%s","android":"%s","history":[%s],"config":{' \
    "$(getprop ro.product.model | tr -d '"\\')" "$(getprop ro.build.version.release | tr -d '"\\')" "$hist"
  sep=
  for k in refresh saver clean dnd scale pkg; do printf '%s"%s":"%s"' "$sep" "$k" "$(get $k)"; sep=,; done
  printf '}}\n'
}

case $1 in
  start) start ;;
  stop) stop ;;
  daemon) daemon ;;
  status) running && echo "running" || echo "stopped"; tail -n 8 "$LOG" 2>/dev/null ;;
  json) json ;;
  set) set_conf "$2" "$3" ;;
  compile) compile ;;
  revert) revert ;;
  log) tail -n 60 "$LOG" 2>/dev/null ;;
  *) echo "usage: sh engine.sh start|stop|status|json|set KEY VALUE|compile|revert|log" >&2; exit 2 ;;
esac
