"use strict";
const $ = (id) => document.getElementById(id);
const fa = (n, digits = 0) => Number(n).toLocaleString("fa-IR", { maximumFractionDigits: digits });
const THERMAL = ["عادی", "کم", "متوسط", "زیاد", "بحرانی", "اضطراری", "خاموشی"];
const NAMES = {
  "com.tencent.ig": "گلوبال", "com.pubg.krmobile": "کره", "com.pubg.imobile": "هند (BGMI)",
  "com.vng.pubgmobile": "ویتنام", "com.rekoo.pubgm": "تایوان",
};
let dir = "";
let counter = 0;
let busy = false;
let last = null;

/** Runs "sh engine.sh <args>" in the background. All args are fixed words from this page. */
function engine(args) {
  return new Promise((resolve, reject) => {
    const name = `simorgh_${counter++}`;
    window[name] = (errno, stdout, stderr) => {
      delete window[name];
      errno === 0 ? resolve(stdout) : reject(new Error(stderr.trim() || `errno ${errno}`));
    };
    ksu.exec(`sh ./engine.sh ${args}`, JSON.stringify({ cwd: dir }), name);
  });
}

function say(text, error = false) {
  $("state").textContent = text;
  $("state").classList.toggle("error", error);
}

function describe(d) {
  if (!d.games.length) return "پابجی روی این گوشی پیدا نشد.";
  if (!d.running) return "خاموش است. برای شروع، دکمه‌ی روشن را بزنید.";
  return d.session ? "بازی باز است و تنظیمات فعال شده." : "روشن است و منتظر باز شدن پابجی.";
}

function render(d) {
  last = d;
  $("device").textContent = `${d.model} · اندروید ${d.android}`;
  $("power").textContent = d.running ? "خاموش کن" : "روشن کن";
  $("power").disabled = busy;
  $("temp").textContent = `${fa(d.temp / 10, 1)}°`;
  $("thermal").textContent = THERMAL[d.thermal] || fa(d.thermal);
  $("mem").textContent = `${fa(d.memFree / 1024, 1)} گیگ`;
  $("cpus").replaceChildren(...d.cpus.map((mhz) => {
    const s = document.createElement("span");
    s.textContent = `${(mhz / 1000).toFixed(2)} GHz`;
    return s;
  }));

  const options = ["auto", ...d.games].map((g) => new Option(g === "auto" ? "خودکار" : NAMES[g], g));
  if ($("pkg").options.length !== options.length) $("pkg").replaceChildren(...options);
  if (!busy) {
    document.querySelectorAll("[data-key]").forEach((el) => {
      if (el === document.activeElement && el.tagName === "SELECT") return;
      const v = d.config[el.dataset.key];
      if (el.type === "checkbox") el.checked = v === "1"; else el.value = v;
    });
  }

  $("empty").hidden = d.history.length > 0;
  $("history").hidden = d.history.length === 0;
  $("history").tBodies[0].replaceChildren(...d.history.slice().reverse().map((h) => {
    const tr = document.createElement("tr");
    const when = new Date(h.at * 1000).toLocaleString("fa-IR", { month: "numeric", day: "numeric", hour: "2-digit", minute: "2-digit" });
    [when, `${fa(Math.round(h.secs / 60))} دقیقه`, fa(h.fps, 1), `${fa(h.temp / 10, 1)}°`,
      h.scale === "off" ? "کامل" : `${fa(h.scale * 100)}٪`].forEach((t) => { tr.insertCell().textContent = t; });
    return tr;
  }));
}

async function refresh(quiet) {
  try {
    const d = JSON.parse(await engine("json"));
    render(d);
    if (!quiet) say(describe(d));
  } catch (e) {
    say(`خواندن وضعیت ناموفق بود: ${e.message}`, true);
  }
}

/** Runs one user action, then shows the real state again. */
async function act(args, working, done) {
  if (busy) return;
  busy = true;
  $("power").disabled = true;
  say(working);
  let failure = null;
  try { await engine(args); } catch (e) { failure = e; }
  busy = false;
  await refresh(true);
  if (failure) say(`انجام نشد: ${failure.message}`, true);
  else say(done || (last ? describe(last) : ""));
}

$("power").onclick = () => act(last && last.running ? "stop" : "start", "چند لحظه صبر کنید…");
$("compile").onclick = () => act("compile", "در حال شروع…", "کامپایل شروع شد. نتیجه در گزارش کار می‌آید.");
$("revert").onclick = () => {
  if (confirm("سیمرغ خاموش شود و همه‌ی تنظیماتش به حالت قبل برگردد؟")) act("revert", "در حال بازگشت…", "همه‌چیز به حالت قبل برگشت.");
};
$("showlog").onclick = async () => {
  const box = $("log");
  box.hidden = !box.hidden;
  if (!box.hidden) {
    try { box.textContent = (await engine("log")) || "—"; } catch (e) { box.textContent = e.message; }
  }
};
document.querySelectorAll("[data-key]").forEach((el) => {
  el.onchange = () => {
    const key = el.dataset.key;
    const value = el.type === "checkbox" ? (el.checked ? "1" : "0") : el.value;
    el.blur();
    act(`set ${key} ${value}`, "در حال ذخیره…",
      key === "scale" ? "ذخیره شد. پابجی را کامل ببندید و دوباره باز کنید." : "ذخیره شد. از بازی بعدی اعمال می‌شود.");
  };
});

if (typeof ksu === "undefined") {
  say("این صفحه باید از داخل AxManager باز شود.", true);
} else {
  const info = ksu.moduleInfo();
  dir = (typeof info === "string" ? JSON.parse(info) : info).moduleDir;
  refresh();
  setInterval(() => { if (!document.hidden && !busy) refresh(true); }, 5000);
}
