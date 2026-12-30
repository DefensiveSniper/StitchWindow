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
const group = $('.group');
const card = $('.card');
const shelf = $('.shelf');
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

for (const [app, win] of Object.entries(wins)) win.innerHTML = `<div class="fit">${(APPS[app] || TALK).h}</div>`;

// 第二个 StitchWindow 窗口，里面先后移来飞书和钉钉
const mate = document.createElement('div');
mate.className = 'group mate';
mate.append(host.cloneNode(true), wins.lark.cloneNode(true));
mate.insertAdjacentHTML('beforeend', '<div class="wait"><img src="icons/lark.webp" alt=""><b></b></div>');
group.after(mate);

const dots = document.createElement('i');
dots.className = 'dots';
dots.innerHTML = '<b></b><b></b>';
icons.wechat.append(dots);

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
    group: box(150, 4, 746, 530), thumb: { x: 4, y: 190, k: .168 }, shelf: { x: 523, y: 562, size: 46, gap: 8 },
    normal: box(80, 90, 720, 450), full: box(0, 0, 900, 640), dmg: box(60, 110, 780, 420),
  },
  phone: {
    w: 640, h: 560,
    base: box(20, 50, 600, 460),
    beside: box(0, 0, 470, 450), out: box(310, 210, 330, 340), drop: { x: 500, y: 400 },
    small: box(20, 40, 440, 446), large: box(20, 40, 600, 490),
    group: box(104, 4, 532, 456), thumb: { x: 2, y: 160, k: .17 }, shelf: { x: 370, y: 490, size: 40, gap: 6 },
    normal: box(70, 55, 480, 450), full: box(0, 0, 640, 560), dmg: box(20, 170, 600, 340),
  },
};
let L;
let rect;          // 底板当前的位置
let dock = [];     // 侧栏里的应用
let active;
let outside = {};  // 不在底板里的窗口
let chats = 1;     // 微信打开的窗口数
let chat = 0;      // 眼前是微信的第几个窗口
let mates = [];    // 移到第二个 StitchWindow 窗口的应用
let ahead = false; // 第二个窗口在台前，第一个收进缩略图

const slotY = index => 60 + index * 47;
const client = r => box(r.x + 80, r.y + 8, r.w - 88, r.h - 16);
const slot = app => ({ x: rect.x + 40, y: rect.y + 8 + slotY(dock.indexOf(app)) + 20 });
const plusAt = () => ({ x: rect.x + 40, y: rect.y + 8 + slotY(dock.length) + 20 });

function put(el, r) {
  el.style.width = `${r.w}px`;
  el.style.height = `${r.h}px`;
  el.style.transform = `translate(${r.x}px, ${r.y}px)`;
}

function render() {
  put(host, rect);
  const front = active === 'wechat' && chat ? 'talk' : active;
  for (const [app, win] of Object.entries(wins)) {
    const free = outside[app];
    win.classList.toggle('loose', !!free);
    win.style.zIndex = free ? free.z : app === front ? 5 : 1;
    win.style.opacity = free || app === front ? 1 : 0;
    const area = free || client(rect);
    put(win, area);
    win.style.setProperty('--z', zoomFor(area.w));

    const index = dock.indexOf(app);
    const icon = icons[app];
    if (!icon) continue;
    icon.classList.toggle('off', index < 0);
    icon.classList.toggle('on', app === active);
    if (index >= 0) icon.style.transform = `translateY(${slotY(index)}px)`;
  }
  plus.style.transform = `translateY(${slotY(dock.length)}px)`;
  dots.classList.toggle('open', chats > 1);
  $$('b', dots).forEach((dot, index) => dot.classList.toggle('on', index === chat));
  renderMate();
}

/** 第二个窗口、两组的缩略图和 Dock。 */
function renderMate() {
  const { x, y, k } = L.thumb;
  const parked = `translate(${x - rect.x * k}px, ${y - rect.y * k}px) scale(${k})`;
  const inStage = 'translate(0px, 0px) scale(1)';
  group.style.transform = ahead ? parked : inStage;
  mate.style.transform = ahead ? inStage : parked;
  group.classList.toggle('away', ahead);
  mate.classList.toggle('away', !ahead);
  mate.classList.toggle('none', !mates.length);
  put($('.host', mate), rect);
  for (const area of [$('.win', mate), $('.wait', mate)]) put(area, client(rect));
  $('.win', mate).style.setProperty('--z', zoomFor(client(rect).w));
  $('.win', mate).style.zIndex = 5;
  $('.wait', mate).style.zIndex = 4;
  $('.wait b', mate).textContent = mates.map(app => APPS[app].n).join('、');
  for (const icon of $$('.app', mate)) {
    const index = mates.indexOf(icon.dataset.app);
    icon.classList.toggle('off', index < 0);
    icon.classList.toggle('on', index === 0);
    if (index >= 0) icon.style.transform = `translateY(${slotY(index)}px)`;
  }
  $('.plus', mate).style.transform = `translateY(${slotY(mates.length)}px)`;

  const { size, gap } = L.shelf;
  shelf.style.padding = `${gap}px`;
  const [first, second] = $$('.stitch', shelf);
  $$('span', shelf).forEach((item, index) => { item.style.width = item.style.height = `${size}px`; item.style.marginLeft = index ? `${gap}px` : 0; });
  second.classList.toggle('none', !mates.length);
  $('img', first).style.opacity = mates.length ? 0 : 1;
  $('svg', first).style.opacity = mates.length ? 1 : 0;
  first.lastElementChild.innerHTML = badge(dock);
  second.firstElementChild.innerHTML = badge(mates);
  shelf.style.transform = `translate(${L.shelf.x}px, ${L.shelf.y}px) translateX(-50%)`;
}

/** 有多个窗口时的 Dock 图标，里面是这一组的前四个应用。尺寸与 StitchWindow.swift 的 DockIcon 一致。 */
function badge(apps) {
  const four = apps.slice(0, 4);
  const side = four.length > 1 ? 272 : 484;
  return `<rect x="100" y="100" width="824" height="824" rx="186" fill="url(#plate)"/><rect x="236" y="184" width="620" height="656" rx="120" fill="#FFF"/>`
    + four.map((app, i) => {
      const alone = four.length === 3 && i === 2;
      const x = four.length === 1 ? 312 : alone ? 418 : 282 + (i % 2) * side;
      const y = four.length === 1 ? 270 : four.length === 2 ? 376 : 240 + (i >> 1) * side;
      return `<image href="icons/${app}.webp" x="${x + side * .09}" y="${y + side * .09}" width="${side * .82}" height="${side * .82}"/>`;
    }).join('')
    + `<path d="${[312, 412, 512, 612, 712].map(y => `M174 ${y + 14}l88-28`).join('')}" stroke="#FFB347" stroke-width="26" stroke-linecap="round"/>`;
}
shelf.innerHTML = [...Object.keys(APPS).map(app => `<span><img class="app-icon" src="icons/${app}.webp" alt=""></span>`),
  '<span class="stitch"><img src="icon.svg" alt=""><svg viewBox="0 0 1024 1024"></svg></span>',
  '<span class="stitch"><svg viewBox="0 0 1024 1024"></svg><em>StitchWindow-工作</em></span>'].join('');

const show = app => { active = app; render(); };

function set(next) {
  rect = next.rect;
  dock = [...next.dock];
  active = next.active;
  outside = next.outside || {};
  chats = 1;
  chat = 0;
  mates = [];
  ahead = false;
  mate.classList.remove('joined');
  shelf.classList.toggle('open', !!next.shelf);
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
/** 舞台里某个元素的中心，换算成舞台坐标。 */
function spot(el) {
  const outer = canvas.getBoundingClientRect();
  const inner = el.getBoundingClientRect();
  const scale = outer.width / L.w;
  return { x: (inner.x + inner.width / 2 - outer.x) / scale, y: (inner.y + inner.height / 2 - outer.y) / scale };
}
const logoAt = () => ({ x: rect.x + 40, y: rect.y + 34 });
const seamMark = '<svg viewBox="0 0 18 26"><path d="M2 7l14-4M2 15l14-4M2 23l14-4"/></svg>';

/** 在 `at` 旁边打开卡片。`middle` 时上下居中，和窗口列表一致；否则像菜单一样靠上对齐。 */
function unfold(html, at, middle) {
  card.innerHTML = seamMark + html;
  const top = Math.round(middle ? at.y - card.offsetHeight / 2 : at.y - 34);
  card.style.transform = `translate(${at.x + 48}px, ${top}px)`;
  card.style.setProperty('--seam', `${at.y - top}px`);
  card.classList.add('open');
}
const list = (name, rows, on) => `<small>${name}</small>${rows.map((row, i) => row ? `<p${i === on ? ' class="on"' : ''}>${row}</p>` : '<hr>').join('')}`;
const chatList = () => unfold(list('微信', ['微信', TALK.n], chat), slot('wechat'), true);
const fold = () => card.classList.remove('open');

/** 点卡片里写着 `text` 的一行。 */
async function choose(text) {
  const row = $$('p, .keep b', card).find(el => el.textContent === text);
  const at = spot(row);
  // 指针停在文字右边，不挡住这一行写了什么
  await glide(row.tagName === 'P' ? { x: at.x + row.offsetWidth / 2 - 26, y: at.y } : at, 480);
  row.classList.add('hot');
  await wait(260);
  await press();
  fold();
}
/** 右键图标，从菜单里选「移到…」。 */
async function send(app, target) {
  await glide(slot(app));
  hint(app);
  await wait(240);
  await press();
  hint();
  unfold(list(APPS[app].n, ['切换到此应用', '移到首位', ...(mates.length ? [`移到「${APPS[mates[0]].n}」`] : []), '移到新窗口', null, '从窗口中移除']), slot(app));
  await wait(420);
  await choose(target);
  dock = dock.filter(other => other !== app);
  mates = [...mates, app];
  render();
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
  windows: {
    pose: () => ({ rect: L.base, dock: all, active: 'wechat' }),
    async play() {
      appear({ x: rect.x + rect.w * .62, y: rect.y + rect.h * .7 });
      await glide(spot($$('.rw', wins.wechat)[1]));
      await wait(160);
      await press();
      await wait(80);
      await press();
      // 聊天窗口从会话旁边弹出，随即收进底板
      canvas.classList.add('direct');
      outside = { talk: { ...box(rect.x + rect.w * .3, rect.y + rect.h * .16, rect.w * .5, rect.h * .62), z: 6 } };
      render();
      void canvas.offsetWidth;
      canvas.classList.remove('direct');
      await wait(260);
      outside = {};
      chats = 2;
      chat = 1;
      render();
      await wait(1150);
      await glide(slot('wechat'));
      chatList();
      await wait(750);
      await press();
      chat = 0;
      render();
      chatList();
      await wait(1000);
      await choose(TALK.n);
      chat = 1;
      render();
      await wait(800);
      await glide(spot($('.lt b', wins.talk)), 750);
      await wait(200);
      await press();
      chats = 1;
      chat = 0;
      render();
      await wait(1100);
    },
    end: () => { chats = 2; chat = 1; render(); chatList(); },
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
  groups: {
    pose: () => ({ rect: L.group, dock: all, active: 'chatgpt', shelf: true }),
    async play() {
      appear({ x: rect.x + 280, y: rect.y + 330 });
      await send('lark', '移到新窗口');
      await wait(900);
      await send('ding', '移到「飞书」');
      await wait(800);
      await glide({ x: L.thumb.x + rect.w * L.thumb.k * .55, y: L.thumb.y + rect.h * L.thumb.k * .6 }, 750);
      await wait(160);
      await press();
      ahead = true;
      render();
      await wait(950);
      mate.classList.add('joined');
      await wait(500);
      await glide(logoAt());
      await wait(160);
      await press();
      unfold(list('飞书、钉钉', ['新建窗口', '重命名当前窗口分组', null, '退出 StitchWindow']), logoAt());
      await wait(420);
      await choose('重命名当前窗口分组');
      unfold('<small>重命名当前窗口分组</small><div class="field" data-hint="飞书、钉钉"><i></i></div><div class="keep"><span>取消</span><b>保存</b></div>', logoAt());
      await wait(520);
      const field = $('.field', card);
      field.classList.add('typed');
      for (const text of ['工', '工作']) { field.innerHTML = `${text}<i></i>`; await wait(240); }
      await choose('保存');
      await wait(260);
      await glide(spot($$('.stitch', shelf)[1]), 800);
      $('em', shelf).classList.add('open');
      await wait(1700);
    },
    end: () => {
      dock = all.slice(0, 4);
      mates = ['lark', 'ding'];
      ahead = true;
      mate.classList.add('joined');
      render();
      $('em', shelf).classList.add('open');
    },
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
  fold();
  $('em', shelf).classList.remove('open');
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
  icon.addEventListener('click', () => {
    tidy();
    // 在多窗口这一屏，再点一次微信就换到它的另一个窗口
    if (current === 'windows' && app === 'wechat' && active === 'wechat') { chats = 2; chat = 1 - chat; }
    show(app);
    replay.hidden = !scenes[current].play;
  });
}
replay.addEventListener('click', () => enter(current));

/* ---------- 滚动：侧栏导航与缝线跟着走 ---------- */

const reel = $('.reel');
const loop = stops.length + .7;                     // 导航加一段缝线分隔，首尾相接
const beads = [...stops.map((el, i) => [el, i]), [$('.dashes'), stops.length - .15]];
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
