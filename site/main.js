const $ = (selector, root = document) => root.querySelector(selector);
const $$ = (selector, root = document) => [...root.querySelectorAll(selector)];

const reduced = matchMedia('(prefers-reduced-motion: reduce)');
const phone = matchMedia('(max-width: 900px) and (orientation: portrait)');

const sections = $$('section');
const stops = $$('.stop');
const seam = $('.seam svg');
const stage = $('.stage');
const canvas = $('.canvas');
const host = $('.host');
const plus = $('.plus');
const menu = $('.menu');
const tip = $('.tip');
const ghost = $('.ghost');
const cursor = $('.cursor');
const dmg = $('.dmg');
const replay = $('.replay');
const wins = Object.fromEntries($$('.win').map(el => [el.dataset.app, el]));
const icons = Object.fromEntries($$('.app').map(el => [el.dataset.app, el]));

// 拖回侧栏时盖在被拖窗口上面的侧栏
const guide = document.createElement('div');
guide.className = 'guide';
guide.append($('.strip').cloneNode(true));
const hole = document.createElement('i');
hole.className = 'hole';
hole.innerHTML = '<img src="icons/lark.webp" alt="">';
$('.strip', guide).append(hole);
tip.before(guide);

for (const [app, win] of Object.entries(wins)) win.innerHTML = `<div class="fit">${APPS[app].h}</div>`;

/* ---------- 舞台坐标 ---------- */

const box = (x, y, w, h) => ({ x, y, w, h });
// 应用界面的缩放：窗口越窄缩得越小，保证列表和正文都放得下
const zoomFor = width => Math.min(.88, Math.max(.6, .44 + width * .00056));
const layouts = {
  desk: {
    w: 900, h: 640,
    base: box(20, 35, 870, 570),
    beside: box(0, 50, 562, 480), out: box(576, 150, 324, 440), drop: { x: 730, y: 320 },
    small: box(20, 40, 600, 450), large: box(20, 40, 870, 560),
    normal: box(80, 90, 720, 450), full: box(0, 0, 900, 640), dmg: box(60, 110, 780, 420),
  },
  phone: {
    w: 640, h: 560,
    base: box(20, 50, 600, 460),
    beside: box(0, 0, 470, 450), out: box(310, 210, 330, 340), drop: { x: 500, y: 400 },
    small: box(20, 40, 440, 446), large: box(20, 40, 600, 490),
    normal: box(70, 55, 480, 450), full: box(0, 0, 640, 560), dmg: box(20, 170, 600, 340),
  },
};
let L;
let rect;          // 底板当前的位置
let dock = [];     // 侧栏里的应用
let active;
let outside = {};  // 不在底板里的窗口

const slotY = index => 60 + index * 47;
const client = r => box(r.x + 80, r.y + 8, r.w - 88, r.h - 16);
const slot = app => ({ x: rect.x + 40, y: rect.y + 8 + slotY(dock.indexOf(app)) + 20 });
const plusAt = () => ({ x: rect.x + 40, y: rect.y + 8 + slotY(dock.length) + 20 });

function put(el, r, turn = 0) {
  el.style.width = `${r.w}px`;
  el.style.height = `${r.h}px`;
  el.style.transform = `translate(${r.x}px, ${r.y}px) rotate(${turn}deg)`;
}

function render() {
  put(host, rect);
  for (const [app, win] of Object.entries(wins)) {
    const free = outside[app];
    win.classList.toggle('loose', !!free);
    win.style.zIndex = free ? free.z : app === active ? 5 : 1;
    win.style.opacity = free || app === active ? 1 : 0;
    const area = free || client(rect);
    put(win, area, free?.turn);
    win.style.setProperty('--z', zoomFor(area.w));

    const index = dock.indexOf(app);
    const icon = icons[app];
    icon.classList.toggle('off', index < 0);
    icon.classList.toggle('on', app === active);
    if (index >= 0) icon.style.transform = `translateY(${slotY(index)}px)`;
  }
  plus.style.transform = `translateY(${slotY(dock.length)}px)`;
}

const show = app => { active = app; render(); };

function set(next) {
  rect = next.rect;
  dock = [...next.dock];
  active = next.active;
  outside = next.outside || {};
  host.style.opacity = next.hidden ? 0 : 1;
  render();
  if (next.hidden) for (const win of Object.values(wins)) win.style.opacity = 0;
  put(dmg, L.dmg);
  dmg.style.opacity = next.hidden ? 1 : 0;
}

/* ---------- 演示脚本 ---------- */

const all = Object.keys(APPS);                     // 侧栏顺序与 README 的演示一致
const three = all.slice(0, 3);
const STOP = Symbol('stop');
let run = 0;
let pointer = { x: 0, y: 0 };

const alive = token => { if (token !== run) throw STOP; };
const wait = async (ms, token = run) => { await new Promise(done => setTimeout(done, ms)); alive(token); };
const ease = t => t < .5 ? 4 * t ** 3 : 1 - (2 - 2 * t) ** 3 / 2;

function tween(ms, step, token = run) {
  return new Promise((done, fail) => {
    const began = performance.now();
    requestAnimationFrame(function frame(now) {
      if (token !== run) return fail(STOP);
      const t = Math.min(1, Math.max(0, (now - began) / ms));
      step(ease(t));
      t < 1 ? requestAnimationFrame(frame) : done();
    });
  });
}

function place(point) {
  pointer = point;
  cursor.style.transform = `translate(${point.x}px, ${point.y}px)`;
}
function glide(to, ms = 650, also = () => {}) {
  const from = { ...pointer };
  return tween(ms, t => {
    place({ x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t });
    also(t);
  });
}
async function press() {
  cursor.classList.add('down');
  await wait(110);
  cursor.classList.remove('down');
}
function appear(point) { place(point); cursor.style.opacity = 1; }

function hint(app) {
  tip.classList.toggle('open', !!app);
  if (!app) return;
  $('b', tip).textContent = APPS[app].n;
  const { x, y } = slot(app);
  tip.style.transform = `translate(${x + 30}px, ${y - 17}px)`;
}
function say(text, y) {
  tip.classList.toggle('open', !!text);
  if (!text) return;
  $('b', tip).textContent = text;
  tip.style.transform = `translate(${rect.x + 70}px, ${y - 13}px)`;
}
/** 显示引导侧栏，`gap` 是让出来的位置。 */
function lead(gap) {
  guide.classList.add('open');
  guide.style.height = `${rect.h}px`;
  guide.style.transform = `translate(${rect.x}px, ${rect.y}px)`;
  const at = index => `translateY(${slotY(index + (index >= gap ? 1 : 0))}px)`;
  for (const icon of $$('.app', guide)) {
    const index = dock.indexOf(icon.dataset.app);
    icon.classList.toggle('off', index < 0);
    icon.classList.toggle('on', icon.dataset.app === active);
    if (index >= 0) icon.style.transform = at(index);
  }
  $('.plus', guide).style.transform = at(dock.length);
  hole.classList.toggle('open', gap !== undefined);
  if (gap !== undefined) hole.style.transform = `translateY(${slotY(gap)}px)`;
}
async function pick(app) {
  await glide(slot(app));
  hint(app);
  await wait(260);
  await press();
  show(app);
  await wait(420);
  hint();
}

const scenes = {
  // 首屏放短片，舞台藏起来，先摆成下一屏的样子
  start: { pose: () => ({ rect: L.base, dock: all, active: 'wechat' }) },
  switch: {
    pose: () => ({ rect: L.base, dock: all, active: 'wechat' }),
    async play() {
      appear({ x: rect.x + 240, y: rect.y + 330 });
      for (const app of ['ding', 'chatgpt', 'lark', 'claude']) { await pick(app); await wait(520); }
    },
    end: () => show('claude'),
  },
  add: {
    pose: () => ({ rect: L.base, dock: three, active: 'chatgpt' }),
    async play() {
      appear({ x: rect.x + 260, y: rect.y + 400 });
      await glide(plusAt());
      plus.classList.add('hot');
      await wait(200);
      await press();
      const at = { x: rect.x + 78, y: plusAt().y - 60 };
      menu.style.transform = `translate(${at.x}px, ${at.y}px)`;
      menu.classList.add('open');
      await wait(450);
      await glide({ x: at.x + 70, y: at.y + 26 }, 450);
      $('[data-pick]').classList.add('hot');
      await wait(300);
      await press();
      menu.classList.remove('open');
      plus.classList.remove('hot');
      const goal = plusAt();
      carry('wechat', { x: at.x + 40, y: at.y + 26 });
      await tween(620, t => carry('wechat', {
        x: at.x + 40 + (goal.x - at.x - 40) * t,
        y: at.y + 26 + (goal.y - at.y - 26) * t - Math.sin(t * Math.PI) * 60,
      }));
      ghost.style.opacity = 0;
      this.end();
      await wait(900);
    },
    end: () => { dock = [...three, 'wechat']; show('wechat'); },
  },
  beside: {
    pose: () => ({ rect: L.beside, dock: all, active: 'chatgpt' }),
    async play() {
      appear({ x: rect.x + 220, y: rect.y + 320 });
      await glide(slot('lark'));
      hint('lark');
      await wait(300);
      hint();
      cursor.classList.add('down');
      icons.lark.style.opacity = .25;
      carry('lark', pointer);
      await glide(L.drop, 1000, () => carry('lark', pointer));
      await wait(260);
      cursor.classList.remove('down');
      ghost.style.opacity = 0;
      icons.lark.style.opacity = '';
      // 新窗口从松手的位置展开
      canvas.classList.add('direct');
      outside = { lark: { ...box(L.drop.x - 60, L.drop.y - 50, 120, 100), z: 6 } };
      render();
      void canvas.offsetWidth;
      canvas.classList.remove('direct');
      this.end();
      await wait(1900);
      await this.back(1);
    },
    /** 拖着窗口标题栏回到侧栏的第 `place` 个位置。 */
    async back(place) {
      const home = outside.lark;
      const grab = { x: home.x + home.w * .55, y: home.y + 24 };
      await glide(grab);
      await wait(160);
      cursor.classList.add('down');
      canvas.classList.add('direct');
      const follow = () => { outside.lark = { ...home, x: home.x + pointer.x - grab.x, y: home.y + pointer.y - grab.y }; render(); };
      await glide({ x: rect.x + rect.w * .62, y: rect.y + rect.h * .4 }, 800, follow);
      lead();
      say('拖到侧栏加入', rect.y + 8 + slotY(dock.length) + 19);
      await wait(600);
      say();
      const y = rect.y + 8 + slotY(place) + 19;
      await glide({ x: rect.x + 42, y: y + 3 }, 750, t => { follow(); if (t > .8) lead(place); });
      say('松开以加入', y);
      await wait(700);
      say();
      cursor.classList.remove('down');
      canvas.classList.remove('direct');
      dock = [...dock.slice(0, place), 'lark', ...dock.slice(place)];
      outside = {};
      show('lark');
      await wait(260);
      guide.classList.remove('open');
      hole.classList.remove('open');
      await glide({ x: rect.x + rect.w * .6, y: rect.y + rect.h * .6 }, 700);
      await wait(500);
    },
    end: () => { dock = dock.filter(app => app !== 'lark'); outside = { lark: { ...L.out, z: 6 } }; render(); },
  },
  size: {
    pose: () => ({ rect: L.small, dock: all, active: 'claude' }),
    async play() {
      const corner = r => ({ x: r.x + r.w - 6, y: r.y + r.h - 6 });
      appear({ x: rect.x + 300, y: rect.y + 250 });
      await glide(corner(rect));
      await wait(200);
      cursor.classList.add('down');
      canvas.classList.add('direct');
      const { small: a, large: b } = L;
      await glide(corner(b), 1300, t => { rect = box(a.x, a.y, a.w + (b.w - a.w) * t, a.h + (b.h - a.h) * t); render(); });
      canvas.classList.remove('direct');
      cursor.classList.remove('down');
      await wait(300);
      await pick('wechat');
      await wait(450);
      await pick('lark');
      await wait(600);
    },
    end: () => { rect = L.large; show('lark'); },
  },
  zoom: {
    pose: () => ({ rect: L.normal, dock: all, active: 'qq' }),
    async play() {
      const title = () => ({ x: rect.x + rect.w * .72, y: rect.y + 26 });
      const twice = async next => { await press(); await wait(90); await press(); rect = next; render(); await wait(1000); };
      appear({ x: rect.x + 330, y: rect.y + 260 });
      await glide(title());
      await wait(200);
      await twice(L.full);
      await pick('chatgpt');
      await wait(400);
      await glide(title());
      await twice(L.normal);
    },
    end: () => { rect = L.normal; show('chatgpt'); },
  },
  get: {
    pose: () => ({ rect: L.normal, dock: all, active: 'wechat', hidden: true }),
    async play() {
      const file = $('figure img', dmg);
      const at = share => ({ x: L.dmg.x + L.dmg.w * share, y: L.dmg.y + L.dmg.h * .47 });
      appear(at(.5));
      await glide(at(.2));
      await wait(200);
      cursor.classList.add('down');
      const from = pointer.x;
      await glide(at(.8), 1100, () => { file.style.transform = `translateX(${pointer.x - from}px)`; });
      cursor.classList.remove('down');
      await tween(260, t => { file.style.transform = `translateX(${pointer.x - from}px) scale(${1 - t})`; });
      await wait(350);
      await tween(300, t => { file.style.transform = `scale(${t})`; });
    },
    end() {},
  },
};

function carry(app, point) {
  ghost.src = `icons/${app}.webp`;
  ghost.style.opacity = 1;
  ghost.style.transform = `translate(${point.x - 24}px, ${point.y - 24}px)`;
}

function tidy() {
  run++;
  canvas.classList.remove('direct');
  cursor.classList.remove('down');
  cursor.style.opacity = ghost.style.opacity = 0;
  menu.classList.remove('open');
  guide.classList.remove('open');
  hole.classList.remove('open');
  plus.classList.remove('hot');
  $('[data-pick]').classList.remove('hot');
  $('figure img', dmg).style.transform = '';
  icons.lark.style.opacity = '';
  hint();
  replay.hidden = true;
}

async function enter(name) {
  tidy();
  const token = run;
  const scene = scenes[name];
  set(scene.pose());
  if (!scene.play) return;
  if (reduced.matches) return scene.end();
  try {
    await wait(1100, token);
    await scene.play();
    cursor.style.opacity = 0;
    replay.hidden = name === 'get';
  } catch (reason) {
    if (reason !== STOP) throw reason;
  }
}

for (const [app, icon] of Object.entries(icons)) {
  icon.addEventListener('click', () => { tidy(); show(app); replay.hidden = !scenes[current].play; });
}
replay.addEventListener('click', () => enter(current));

/* ---------- 滚动：侧栏导航与缝线跟着走 ---------- */

const reel = $('.reel');
const loop = 7.7;                                   // 七个导航加一段缝线分隔，首尾相接
const beads = [...stops.map((el, i) => [el, i]), [$('.dashes'), 6.85]];
let current;

function follow() {
  const progress = scrollY / sections[0].offsetHeight;
  const room = reel.clientHeight / 2;
  const step = Math.max(phone.matches ? 66 : 88, Math.min(112, reel.clientHeight / 7));
  for (const [el, i] of beads) {
    const distance = ((i - progress + loop * 1.5) % loop) - loop / 2;
    const y = distance * step;
    el.style.transform = `translateY(${y}px) scale(${1 - Math.min(Math.abs(distance), 3) * .06})`;
    el.style.visibility = Math.abs(y) > room + step / 2 ? 'hidden' : '';
  }
  seam.style.transform = `translateY(${-((scrollY * .4) % 60)}px)`;

  const name = sections[Math.min(sections.length - 1, Math.max(0, Math.round(progress)))].id;
  if (name === current) return;
  current = document.body.dataset.screen = name;
  for (const stop of stops) {
    if (stop.hash === `#${name}`) stop.setAttribute('aria-current', 'true');
    else stop.removeAttribute('aria-current');
  }
  enter(name);
  playFilm();
}

function fit() {
  L = phone.matches ? layouts.phone : layouts.desk;
  const scale = Math.min(stage.clientWidth / L.w, stage.clientHeight / L.h);
  canvas.style.width = `${L.w}px`;
  canvas.style.height = `${L.h}px`;
  canvas.style.transform = `scale(${scale}) translate(-50%, -50%)`;
}

/* 滚轮每次翻一屏。原生吸附会把鼠标滚轮的一小格弹回原处，触控板的惯性又会连翻几屏，所以自己处理。 */
let paging = false;
let spent = false;                                  // 这次手势已经翻过一屏
let pulled = 0;
let lastWheel = { at: 0, size: 0 };

function goTo(section) {
  const from = scrollY;
  const distance = section.offsetTop - from;
  if (!distance) return;
  if (reduced.matches) return scrollTo(0, from + distance);
  const root = document.documentElement;
  const duration = 760 + 90 * (Math.abs(distance) / innerHeight - 1);
  const began = performance.now();
  paging = true;
  root.style.scrollSnapType = 'none';
  requestAnimationFrame(function frame(now) {
    const t = Math.min(1, Math.max(0, (now - began) / duration));
    scrollTo(0, from + distance * ease(t));
    if (t < 1) return requestAnimationFrame(frame);
    root.style.scrollSnapType = '';
    paging = false;
  });
}

addEventListener('wheel', event => {
  if (event.ctrlKey || !event.deltaY) return; // 捏合缩放
  event.preventDefault();
  if (cinema.open) return;
  const size = Math.abs(event.deltaY);
  const paused = event.timeStamp - lastWheel.at > 140;
  const pushed = size > lastWheel.size * 1.4 + 4;
  lastWheel = { at: event.timeStamp, size };
  if (paging) return;
  if (paused || (spent && pushed)) { spent = false; pulled = 0; }
  if (spent) return;
  pulled += event.deltaY;
  if (Math.abs(pulled) < 24) return;
  spent = true;
  const next = sections[sections.findIndex(s => s.id === current) + Math.sign(pulled)];
  if (next) goTo(next);
}, { passive: false });

for (const link of $$('a[href^="#"]')) {
  link.addEventListener('click', event => {
    event.preventDefault();
    if (!paging) goTo($(link.hash));
  });
}

let width = innerWidth;
addEventListener('scroll', follow, { passive: true });
addEventListener('resize', () => {
  fit();
  if (innerWidth !== width) { width = innerWidth; current = undefined; }
  follow();
});

/* ---------- 首屏短片 ---------- */

const film = $('.film video');
const cinema = $('.cinema');
const screenVideo = $('video', cinema);
// 减弱动态效果或省流量时不自动播放，只显示一张能看懂的画面
const still = () => reduced.matches || navigator.connection?.saveData;

function playFilm() {
  if (current !== 'start' || cinema.open || document.hidden) return film.pause();
  if (still()) { film.pause(); film.poster = 'film-still.jpg'; return; }
  film.muted = true;
  film.play().catch(() => { if (film.paused && !film.currentTime && current === 'start' && !cinema.open) film.poster = 'film-still.jpg'; });
}
function openFilm() {
  if (!screenVideo.src) screenVideo.src = film.src;
  cinema.showModal();
  film.pause();
  screenVideo.currentTime = 0;
  screenVideo.play().catch(() => {});
}
$('.watch').addEventListener('click', openFilm);
film.addEventListener('click', openFilm);
$('.close').addEventListener('click', () => cinema.close());
cinema.addEventListener('click', event => { if (event.target === cinema) cinema.close(); });
cinema.addEventListener('close', () => { screenVideo.pause(); playFilm(); });
screenVideo.addEventListener('ended', () => { if (!document.fullscreenElement) cinema.close(); });
document.addEventListener('visibilitychange', playFilm);
reduced.addEventListener('change', playFilm);

/* ---------- 启动 ---------- */

fit();
canvas.classList.add('direct');
follow();
void canvas.offsetWidth;
canvas.classList.remove('direct');
canvas.classList.add('ready');

/* ---------- 使用人数 ---------- */

const usage = $('.usage');

// 只展示已结束的一天。统计按世界时换日，与访客的“昨日”对不上时改写日期。
async function showUsage(source) {
  const { days } = await (await fetch(source)).json();
  const last = days.at(-1);
  if (!last || last.users < 10 || Date.now() - Date.parse(last.date) > 7 * 864e5) return;
  const yesterday = new Date();
  yesterday.setDate(yesterday.getDate() - 1);
  const [year, month, day] = last.date.split('-').map(Number);
  const matches = yesterday.getFullYear() === year && yesterday.getMonth() + 1 === month && yesterday.getDate() === day;
  $('span', usage).textContent = matches ? '昨日' : `${month} 月 ${day} 日`;
  $('b', usage).textContent = last.users.toLocaleString('zh-CN');
  usage.hidden = false;
}
if (usage.dataset.source) showUsage(usage.dataset.source).catch(() => {});
