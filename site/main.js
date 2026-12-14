// Mochinotch 랜딩. 손에 닿는 움직임은 전부 용수철이다. 지금 화면에 보이는 값에서 출발하고, 언제든 방향을 바꿀 수 있다.
// 스크롤에 붙은 장면은 스크롤 위치만으로 정해진다. 올리면 그대로 되감긴다.

import { createEdge } from './edge.js';

const reduceMotion = matchMedia('(prefers-reduced-motion: reduce)');
const clamp = (v, lo = 0, hi = 1) => Math.min(hi, Math.max(lo, v));
const lerp = (a, b, t) => a + (b - a) * t;
const smooth = (t) => { const x = clamp(t); return x * x * (3 - 2 * x); };
const span = (v, a, b) => clamp((v - a) / (b - a));

/* ───────── 용수철 ─────────
   Apple식 두 숫자. damping 1이면 넘치지 않고, 낮을수록 출렁인다. response는 목표에 닿는 빠르기(초). */
class Spring {
  constructor(value, { damping = 1, response = 0.4 } = {}) {
    this.value = value;
    this.target = value;
    this.velocity = 0;
    this.damping = damping;
    this.response = response;
  }
  to(target, options) {
    if (options) Object.assign(this, options);
    this.target = target;
  }
  kick(velocity) { this.velocity += velocity; }
  step(dt) {
    const k = (2 * Math.PI / this.response) ** 2;
    const c = 4 * Math.PI * this.damping / this.response;
    const steps = Math.max(1, Math.ceil(dt / (1 / 240)));
    const h = dt / steps;
    for (let i = 0; i < steps; i++) {
      const a = -k * (this.value - this.target) - c * this.velocity;
      this.velocity += a * h;
      this.value += this.velocity * h;
    }
  }
  get resting() { return Math.abs(this.value - this.target) < 0.05 && Math.abs(this.velocity) < 0.5; }
}

/** 여러 용수철을 한 프레임 시계로 돌린다. 모두 멈추면 시계도 쉰다. */
function animator(springs, render) {
  let frame = 0;
  let last = 0;
  const tick = (now) => {
    const dt = Math.min(1 / 30, (now - last) / 1000 || 1 / 60);
    last = now;
    springs.forEach((s) => s.step(dt));
    render();
    frame = springs.every((s) => s.resting) ? 0 : requestAnimationFrame(tick);
  };
  return () => {
    if (frame) return;
    last = performance.now();
    frame = requestAnimationFrame(tick);
  };
}

/* ───────── 화면 비율 ─────────
   무대는 실제 맥 화면의 점 단위로 그리고, 칸 폭에 맞춰 통째로 줄인다. 그래서 앱과 같은 숫자를 그대로 쓴다. */
function fitStage(screen, stage, width, height) {
  const fit = () => {
    const scale = screen.clientWidth / width;
    stage.style.transform = `scale(${scale})`;
    screen.style.height = `${height * scale + (screen.offsetHeight - screen.clientHeight)}px`;
  };
  new ResizeObserver(fit).observe(screen);
  fit();
}

/* ───────── 노치 ───────── */
const SHAPES = {
  idle: { w: 220, h: 38, r: 10, shift: 0, shoulder: 6 },
  compact: { w: 456, h: 38, r: 10, shift: 0, shoulder: 6 },
  peek: { w: 264, h: 38, r: 10, shift: 22, shoulder: 6 },
  expanded: { w: 418, h: 300, r: 30, shift: 0, shoulder: 16 },
  drop: { w: 416, h: 162, r: 24, shift: 0, shoulder: 16 },
};
/** 작업 완료를 알리는 도구. 화면 가장자리 색은 앱과 같다. */
/** 앱의 AgentTool.edgeTintRGB·edgeRim·edgePrism과 같은 값이다. */
const AGENTS = {
  claude: { name: 'Claude', icon: 'img/claude.png', rgb: [0.95, 0.45, 0.27] },
  cursor: { name: 'Cursor', icon: 'img/cursor.png', rgb: [0.74, 0.78, 0.86], rim: 2.2 },
  codex: { name: 'Codex', icon: 'img/codex.png', rgb: [1, 1, 1] },
  kiro: { name: 'Kiro', icon: 'img/kiro.png', rgb: [0.53, 0.30, 0.96] },
  antigravity: { name: 'Antigravity', icon: 'img/antigravity.png', rgb: [0.26, 0.52, 0.96], prism: true },
};

const LAYER_SHAPE = {
  idle: 'idle', agent: 'compact', confirm: 'compact', charge: 'compact',
  peek: 'peek', expanded: 'expanded', drop: 'drop',
};

const NOTCH_LAYERS = `
  <div class="layer" data-layer="agent" style="--w:456px">
    <div class="ear"><img src="img/claude.png" alt="" class="app-icon" data-agent-icon><span data-agent-name>Claude</span></div>
    <div class="ear"><span class="ok">완료</span></div>
  </div>
  <div class="layer" data-layer="confirm" style="--w:456px">
    <div class="ear"><img src="img/claude.png" alt="" class="app-icon"><span>Claude</span></div>
    <div class="ear"><span class="warn">확인</span></div>
  </div>
  <div class="layer" data-layer="peek" style="--w:264px">
    <span class="msg-icon"><span class="badge">1</span></span>
  </div>
  <div class="layer" data-layer="charge" style="--w:456px">
    <div class="ear"><span class="soft-tile charge"><svg viewBox="0 0 24 24"><use href="#i-bolt"/></svg></span><span>충전</span></div>
    <div class="ear"><span class="ok">82%</span></div>
  </div>
  <div class="layer expanded" data-layer="expanded" style="--w:418px">
    <div class="list">
      <div class="row"><img src="img/claude.png" alt="" class="row-icon"><div><b>Claude Code</b><small>작업 완료</small></div><time>방금</time></div>
      <div class="row"><img src="img/cursor.png" alt="" class="row-icon"><div><b>Cursor</b><small>작업 완료 · 테스트 12개 통과</small></div><time>2분</time></div>
      <div class="row"><span class="row-icon soft-tile charge"><svg viewBox="0 0 24 24"><use href="#i-bolt"/></svg></span><div><b>충전 중 · 82%</b><small>전원이 연결됐어요</small></div><time>3분</time></div>
      <div class="row"><span class="row-icon msg-icon"></span><div><b>미쿠</b><small>오늘 저녁 7시 괜찮아?</small></div><time>5분</time></div>
    </div>
  </div>
  <div class="layer drop" data-layer="drop" style="--w:416px">
    <div class="slot airdrop"><span class="disc"><svg viewBox="0 0 24 24"><use href="#i-airdrop"/></svg></span><b>AirDrop</b><small>가까운 기기로 보내요</small></div>
    <div class="slot keep"><span class="disc"><svg viewBox="0 0 24 24"><use href="#i-tray"/></svg></span><b>맡기기</b><small>노치에 잠깐 넣어 둬요</small></div>
  </div>`;

class Notch {
  constructor(el) {
    this.el = el;
    el.querySelector('.notch-body').innerHTML = NOTCH_LAYERS;
    this.layers = [...el.querySelectorAll('.layer')];
    this.badge = el.querySelector('.badge');
    this.w = new Spring(220);
    this.h = new Spring(38);
    this.r = new Spring(10);
    this.shift = new Spring(0);
    this.shoulder = new Spring(6);
    const springs = [this.w, this.h, this.r, this.shift, this.shoulder];
    this.run = animator(springs, () => {
      el.style.width = `${this.w.value}px`;
      el.style.height = `${Math.max(30, this.h.value)}px`;
      el.style.borderRadius = `0 0 ${this.r.value}px ${this.r.value}px`;
      el.style.transform = `translateX(calc(-50% + ${this.shift.value}px))`;
      el.style.setProperty('--shoulder', `${this.shoulder.value}px`);
    });
    this.state = 'idle';
  }

  /** 같은 모양이면 아무것도 하지 않는다. 스크롤이 매 프레임 불러도 된다. */
  show(name, { bounce = false } = {}) {
    if (name === this.state) return;
    this.state = name;
    const target = SHAPES[LAYER_SHAPE[name]];
    const growing = target.w > this.w.value + 1 || target.h > this.h.value + 1;
    // 커질 때는 툭 친 듯 조금 넘치고, 접힐 때는 넘치지 않고 조용히 앉는다.
    const feel = reduceMotion.matches
      ? { damping: 1, response: 0.22 }
      : growing ? { damping: 0.76, response: 0.42 } : { damping: 1, response: 0.34 };
    for (const key of ['w', 'h', 'r', 'shift', 'shoulder']) this[key].to(target[key], feel);
    if (bounce && !reduceMotion.matches) this.h.kick(260);
    this.layers.forEach((l) => l.classList.toggle('on', l.dataset.layer === name));
    this.run();
  }

  setAgent(key) {
    const agent = AGENTS[key];
    this.el.querySelector('[data-agent-icon]').src = agent.icon;
    this.el.querySelector('[data-agent-name]').textContent = agent.name;
  }

  /** 지금 모양 그대로 한 번 말랑하게 늘어난다. 도구를 바꿨을 때 쓴다. */
  pop() {
    if (reduceMotion.matches) return;
    this.h.kick(260);
    this.run();
    const layer = this.layers.find((l) => l.dataset.layer === this.state);
    layer?.classList.remove('on');
    requestAnimationFrame(() => layer?.classList.add('on'));
  }

  setBadge(count) {
    if (!this.badge || this.badge.textContent === String(count)) return;
    this.badge.textContent = count;
    this.badge.classList.remove('bump');
    void this.badge.offsetWidth;
    this.badge.classList.add('bump');
  }

  setArmed(armed) {
    this.el.querySelector('.slot.keep')?.classList.toggle('armed', armed);
  }
}

/* ───────── 맡긴 사진 ───────── */
function createShelf(el, notchHeight = 38) {
  const CARD = 40;
  const FAN = [[0, -3], [-9, -10], [9, 8]];
  const cards = [];
  let shown = -1;
  let badge = null;
  return {
    /** 맨 앞 사진이 마지막이다. */
    set(sources) {
      const key = sources.join('|');
      if (key === shown) return;
      shown = key;
      while (cards.length > sources.length) cards.pop().remove();
      sources.forEach((src, index) => {
        let card = cards[index];
        if (!card) {
          card = document.createElement('div');
          card.className = 'shelf-card';
          card.innerHTML = '<img alt="">';
          // 날아온 사진과 같은 자리에 바로 그린다
          card.style.transition = 'none';
          el.append(card);
          cards.push(card);
          requestAnimationFrame(() => requestAnimationFrame(() => { card.style.transition = ''; }));
        }
        card.querySelector('img').src = src;
        const slot = Math.min(sources.length - 1 - index, FAN.length - 1);
        const [x, angle] = FAN[slot];
        card.style.top = `${notchHeight - CARD + 11}px`;
        card.style.transform = `translateX(${x}px) rotate(${angle}deg)`;
        card.style.zIndex = index;
      });
      if (sources.length > 1) {
        if (!badge) {
          badge = document.createElement('span');
          badge.className = 'shelf-badge';
          el.append(badge);
        }
        badge.textContent = sources.length;
        // 사진 옆에 붙인다. 사진 위에 얹으면 기울어진 모서리에 숫자가 가린다.
        badge.style.top = `${notchHeight - CARD + 11 + CARD - 11 / 2 - 6}px`;
        badge.style.left = `${sources.length > 2 ? 34 : 25}px`;
      } else if (badge) {
        badge.remove();
        badge = null;
      }
    },
  };
}

/* ───────── 스크린샷이 노치로 끌려가는 길 ─────────
   앱(ScreenshotFlight.swift)과 같은 숫자다. 오른쪽 아래로 당겨졌다 탁 놓이고, 크게 휘어 노치에 꽂힌 뒤 튕겨 앉는다. */
const PULL = {
  handleA: [-0.62, 0], handleB: [0, 0.5],
  windup: 0.2, pullback: [28, 12],
  travel: 0.5, launch: 2.9, arrive: 0.35,
  plugLift: 28, plugDecay: 4.2, plugWaves: 3,
  stretch: 0.42, taper: 24, trailing: 1,
};
const TEMPO = 0.9;
const PLUG_OMEGA = 14;

class Flight {
  constructor(start, end, card = 40) {
    this.start = start;
    this.end = end;
    this.card = card;
    const o = { x: start.x + start.w / 2, y: start.y + start.h / 2 };
    const dx = o.x - end.x;
    const dy = o.y - end.y;
    this.o = o;
    this.a = { x: o.x + dx * PULL.handleA[0], y: o.y + dy * PULL.handleA[1] };
    this.b = { x: end.x + dx * PULL.handleB[0], y: end.y + dy * PULL.handleB[1] };
    // 길이를 따라 고르게 움직이도록 미리 잰 표
    this.table = [[0, 0]];
    let total = 0;
    let last = o;
    for (let i = 1; i <= 160; i++) {
      const t = i / 160;
      const p = this.bezier(t);
      total += Math.hypot(p.x - last.x, p.y - last.y);
      this.table.push([total, t]);
      last = p;
    }
    this.length = Math.max(1, total);
  }
  get duration() {
    return (PULL.windup + PULL.travel + PULL.plugWaves * Math.PI / PLUG_OMEGA) / TEMPO;
  }
  bezier(t) {
    const u = 1 - t;
    const [a, b, c, d] = [u * u * u, 3 * u * u * t, 3 * u * t * t, t * t * t];
    return {
      x: a * this.o.x + b * this.a.x + c * this.b.x + d * this.end.x,
      y: a * this.o.y + b * this.a.y + c * this.b.y + d * this.end.y,
    };
  }
  pathPoint(progress) {
    const target = clamp(progress, 0, 1) * this.length;
    let lo = 0;
    let hi = this.table.length - 1;
    while (hi - lo > 1) {
      const mid = (lo + hi) >> 1;
      if (this.table[mid][0] < target) lo = mid; else hi = mid;
    }
    const [la, ta] = this.table[lo];
    const [lb, tb] = this.table[hi];
    return this.bezier(ta + (tb - ta) * (target - la) / Math.max(0.0001, lb - la));
  }
  progress(seconds) {
    const t = seconds - PULL.windup;
    if (t <= 0) return 0;
    if (t >= PULL.travel) return 1;
    const u = t / PULL.travel;
    const v0 = PULL.launch;
    const v1 = PULL.arrive;
    return v0 * u + (3 - 2 * v0 - v1) * u * u + (v0 + v1 - 2) * u * u * u;
  }
  point(seconds) {
    const t = Math.max(0, seconds);
    const [px, py] = PULL.pullback;
    if (t < PULL.windup) {
      const pull = Math.sin(Math.PI / 2 * t / PULL.windup);
      return { x: this.o.x + px * pull, y: this.o.y + py * pull };
    }
    const p = this.pathPoint(this.progress(t));
    const flying = t - PULL.windup;
    if (flying < PULL.travel) {
      const release = Math.max(0, 1 - flying / 0.12);
      return { x: p.x + px * release * release, y: p.y + py * release * release };
    }
    const tau = flying - PULL.travel;
    p.y -= PULL.plugLift * Math.exp(-PULL.plugDecay * tau) * Math.sin(PLUG_OMEGA * tau);
    return p;
  }
  pose(time) {
    const s = time * TEMPO;
    const here = this.point(s);
    const before = this.point(s - 1 / 120);
    const vx = (here.x - before.x) * 120;
    const vy = (here.y - before.y) * 120;
    const speed = Math.hypot(vx, vy);
    const heading = speed > 1 ? Math.atan2(vy, vx) : 0;
    const progress = this.progress(s);
    const shrink = 1 - (1 - clamp(progress * 1.35)) ** 2.2;
    const width = lerp(this.start.w, this.card, shrink);
    const height = lerp(this.start.h, this.card, shrink);
    const coil = Math.sin(Math.PI * clamp(s / PULL.windup));
    const landAt = PULL.windup + PULL.travel + Math.PI / PLUG_OMEGA * 1.4;
    const land = Math.exp(-(((s - landAt) / 0.07) ** 2));
    const lean = clamp(-vx / 380, -11, 11);
    const settle = clamp(progress) ** 2 * (3 - 2 * clamp(progress));
    const pace = Math.tanh(speed / 4200);
    const stretch = PULL.stretch * pace;
    const tail = stretch * Math.max(width, height) / 2 * PULL.trailing;
    return {
      x: here.x - Math.cos(heading) * tail,
      y: here.y - Math.sin(heading) * tail,
      width,
      height,
      tilt: lean * (1 - settle * 0.6) - 3 * settle,
      border: lerp(0, 2, shrink),
      corner: lerp(10, 7, shrink),
      opacity: clamp(s / 0.05),
      shadow: 1 - 0.75 * shrink,
      stretch,
      heading,
      taper: PULL.taper * pace,
      squishX: 1 + 0.14 * coil + 0.1 * land,
      squishY: 1 - 0.14 * coil - 0.12 * land,
    };
  }
}

function paintFlyer(el, pose) {
  el.style.width = `${pose.width}px`;
  el.style.height = `${pose.height}px`;
  el.style.padding = `${pose.border}px`;
  el.style.borderRadius = `${pose.corner}px`;
  el.style.opacity = pose.opacity;
  el.style.boxShadow = `0 ${1 + 5 * pose.shadow}px ${5 + 18 * pose.shadow}px rgba(0,0,0,${0.22 + 0.16 * pose.shadow})`;
  // 오른쪽부터 적용된다: 기울기 → 가는 방향 맞추기 → 늘이기 → 뒤 좁히기 → 되돌리기 → 눌림 → 자리
  el.style.transform = [
    `translate(${pose.x - pose.width / 2}px, ${pose.y - pose.height / 2}px)`,
    `scale(${pose.squishX}, ${pose.squishY})`,
    `rotate(${pose.heading}rad)`,
    `perspective(520px) rotateY(${-pose.taper}deg)`,
    `scale(${1 + pose.stretch}, ${1 / (1 + pose.stretch)})`,
    `rotate(${-pose.heading}rad)`,
    `rotate(${pose.tilt}deg)`,
  ].join(' ');
}


/* ───────── 첫 화면 ───────── */
function hero() {
  const screen = document.getElementById('hero-screen');
  const stage = document.getElementById('hero-stage');
  const el = document.getElementById('hero-notch');
  const edge = createEdge(screen.querySelector('.edge'));
  fitStage(screen, stage, 900, 330);
  new ResizeObserver(() => edge.resize(900, 330, screen.clientWidth / 900)).observe(screen);
  const notch = new Notch(el);
  const shine = (key) => { if (!reduceMotion.matches) edge.play(AGENTS[key]); };

  // 혼자 돌아가는 하루. 올리면 언제든 멈추고 펼친다.
  const script = [
    { wait: 1400 },
    { layer: 'agent', agent: 'claude', bounce: true, hold: 3200 },
    { layer: 'idle', hold: 900 },
    { layer: 'peek', hold: 2400 },
    { layer: 'idle', hold: 900 },
    { layer: 'charge', hold: 2600 },
    { layer: 'idle', hold: 900 },
    { layer: 'agent', agent: 'cursor', bounce: true, hold: 3200 },
    { layer: 'idle', hold: 1200 },
  ];
  let step = 0;
  let timer = 0;
  let open = false;
  let visible = true;
  const next = () => {
    clearTimeout(timer);
    if (open || !visible) return;
    const item = script[step++ % script.length];
    if (item.layer) {
      if (item.agent) {
        notch.setAgent(item.agent);
        shine(item.agent);
      }
      notch.show(item.layer, { bounce: item.bounce });
    }
    timer = setTimeout(next, item.hold ?? item.wait);
  };
  const expand = (want) => {
    if (want === open) return;
    open = want;
    clearTimeout(timer);
    notch.show(want ? 'expanded' : 'idle');
    if (!want) timer = setTimeout(next, 1200);
  };
  el.addEventListener('pointerenter', (e) => { if (e.pointerType === 'mouse') expand(true); });
  el.addEventListener('pointerleave', (e) => { if (e.pointerType === 'mouse') expand(false); });
  el.addEventListener('pointerdown', (e) => { if (e.pointerType !== 'mouse') expand(!open); });
  el.addEventListener('keydown', (e) => {
    if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); expand(!open); }
    if (e.key === 'Escape') expand(false);
  });
  el.addEventListener('blur', () => expand(false));
  new IntersectionObserver(([entry]) => {
    visible = entry.isIntersecting;
    if (visible && !open) next(); else clearTimeout(timer);
  }).observe(screen);

  // 내리면 글은 위로 물러나며 옅어지고, 기기는 조금 다가온다
  const copy = document.querySelector('.hero-copy');
  const device = document.getElementById('hero-device');
  return () => {
    const y = window.scrollY;
    const h = window.innerHeight;
    const p = clamp(y / (h * 0.7));
    copy.style.opacity = 1 - smooth(p) * 0.9;
    copy.style.transform = `translateY(${-p * 60}px) scale(${1 - p * 0.04})`;
    const d = clamp(y / (h * 0.9));
    device.style.transform = `scale(${1 + smooth(d) * 0.06})`;
  };
}

/* ───────── 스크롤 이야기 ───────── */
const STEPS = 7;

function story() {
  const section = document.getElementById('story');
  const screen = document.getElementById('story-screen');
  const stage = document.getElementById('story-stage');
  const edge = createEdge(document.getElementById('story-edge'));
  const notchEl = document.getElementById('story-notch');
  const thumb = document.getElementById('story-thumb');
  const flyer = document.getElementById('story-flyer');
  const file = document.getElementById('story-file');
  const flash = document.getElementById('story-flash');
  const steps = [...section.querySelectorAll('.story-step')];
  const dots = [...section.querySelectorAll('.story-dots li')];
  // 좁은 화면에서는 노치 둘레를 크게 보여 준다. 무대 폭을 줄이면 같은 숫자로 더 가까이 찍힌다.
  let W = 1100;
  let H = 580;
  let flight;
  let fileFrom;
  let fileTo;
  const layout = () => {
    const narrow = screen.clientWidth < 640;
    W = narrow ? 640 : 1100;
    H = narrow ? 620 : 580;
    stage.style.width = `${W}px`;
    stage.style.height = `${H}px`;
    const scale = screen.clientWidth / W;
    stage.style.transform = `scale(${scale})`;
    screen.style.height = `${H * scale + (screen.offsetHeight - screen.clientHeight)}px`;
    edge.resize(W, H, scale);
    // 스크린샷은 오른쪽 아래 썸네일 자리에서 출발해 노치 아래 맨 앞 사진 자리에 꽂힌다
    flight = new Flight({ x: W - 18 - 154, y: H - 18 - 100, w: 154, h: 100 }, { x: W / 2, y: 38 - 20 + 11 }, 40);
    // 파일은 왼쪽 창에서 집어 맡기기 칸으로 끌고 간다
    fileFrom = { x: W * 0.27, y: H - 180 };
    fileTo = { x: W / 2 + 94, y: 96 };
  };
  new ResizeObserver(layout).observe(screen);
  layout();
  const notch = new Notch(notchEl);
  const shelf = createShelf(document.getElementById('story-shelf'));

  // 다른 도구로 바꿔 볼 수 있다. 누르는 순간 바뀌고, 노치가 다시 톡 튀어나오며 가장자리 빛이 다시 쏟아진다.
  let agent = 'claude';
  let edgeShown = false;
  const picker = [...section.querySelectorAll('.agent-picker [data-agent]')];
  const pick = (button) => {
    const key = button.dataset.agent;
    picker.forEach((b) => b.setAttribute('aria-checked', String(b === button)));
    agent = key;
    notch.setAgent(key);
    if (notch.state === 'agent') {
      notch.pop();
      if (!reduceMotion.matches) edge.play(AGENTS[key]);
      edgeShown = true;
    }
  };
  picker.forEach((button) => button.addEventListener('pointerdown', () => pick(button)));
  picker.forEach((button) => button.addEventListener('keydown', (e) => {
    if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); pick(button); }
  }));

  const SHOT = 'img/shot-1.jpg';
  const FILE = 'img/shot-2.jpg';

  // 스크롤 위치를 바로 쓰지 않고 넘치지 않는 용수철로 따라간다. 휠 한 칸에 장면이 휙 넘어가지 않는다.
  const follow = new Spring(0, { damping: 1, response: reduceMotion.matches ? 0.12 : 0.55 });
  const target = () => {
    const rect = section.getBoundingClientRect();
    const total = section.offsetHeight - window.innerHeight;
    return clamp(-rect.top / total) * STEPS;
  };
  const glide = animator([follow], () => render(follow.value));
  let first = true;
  const draw = () => {
    const next = target();
    if (first) { first = false; follow.value = next; }
    // 멀리 점프했으면(목차 링크 등) 따라가지 않고 바로 옮긴다
    if (Math.abs(next - follow.value) > 2.5) { follow.value = next; follow.velocity = 0; }
    follow.to(next);
    glide();
  };
  const render = (p) => {
    const step = Math.min(STEPS - 1, Math.floor(p));
    const local = p - step;

    // 글: 자기 차례 가운데에서 가장 진하고, 앞뒤로 밀려나며 옅어진다
    steps.forEach((el, i) => {
      const d = p - (i + 0.5);
      const o = clamp(1 - Math.abs(d) * 2.4);
      el.style.opacity = o;
      el.style.transform = `translateY(${-d * 36}px)`;
      el.style.visibility = o > 0 ? 'visible' : 'hidden';
    });
    dots.forEach((dot, i) => dot.classList.toggle('on', i === step));

    // 노치: 장면 앞뒤 끝에서는 접혀 있다가 장면 안에서 펼쳐진다
    const inside = local > 0.12 && local < 0.9;
    let layer = 'idle';
    let bounce = false;
    switch (step) {
      case 0:
        if (inside) layer = 'peek';
        notch.setBadge(local < 0.5 ? 1 : 2);
        break;
      case 1: if (inside) layer = 'charge'; break;
      case 2: if (inside) { layer = 'agent'; bounce = true; } break;
      case 3: if (inside) layer = 'confirm'; break;
      case 4: if (inside) layer = 'expanded'; break;
      case 6: if (local > 0.26 && local < 0.7) layer = 'drop'; break;
      default: break;
    }
    notch.show(layer, { bounce });

    // AI 완료: 노치가 펼쳐지는 순간 앱처럼 가장자리 빛이 한 번 쏟아진다. 장면을 벗어나면 식는다.
    if (layer === 'agent' && !edgeShown) {
      edgeShown = true;
      if (!reduceMotion.matches) edge.play(AGENTS[agent]);
    } else if (layer !== 'agent' && edgeShown) {
      edgeShown = false;
      edge.stop();
    }

    // 스크린샷: 찰칵, 썸네일이 밀려 들어오고, 스크롤에 맞춰 노치로 끌려간다
    const shooting = step === 5;
    const flashO = shooting ? Math.max(0, 0.5 - Math.abs(local - 0.06) * 8) : 0;
    flash.style.opacity = flashO.toFixed(3);
    const slideIn = shooting ? smooth(span(local, 0.06, 0.2)) : 0;
    const flyT = shooting ? span(local, 0.3, 0.86) : step > 5 ? 1 : 0;
    const flying = shooting && flyT > 0 && flyT < 1;
    thumb.style.opacity = shooting && flyT === 0 && slideIn > 0 ? 1 : 0;
    thumb.style.transform = `translateX(${(1 - slideIn) * 200}px)`;
    if (flying) {
      flyer.style.display = 'block';
      paintFlyer(flyer, flight.pose(flyT * flight.duration));
    } else {
      flyer.style.display = 'none';
    }

    // 파일 맡기기: 끌고 가면 놓을 자리가 열리고, 맡기기 칸 위에서 놓으면 노치 아래로 들어간다
    const dragging = step === 6 && local > 0.06 && local < 0.68;
    if (dragging) {
      const t = smooth(span(local, 0.08, 0.55));
      // 가볍게 휘어 오르는 길
      const x = lerp(fileFrom.x, fileTo.x, t);
      const y = lerp(fileFrom.y, fileTo.y, t) - Math.sin(Math.PI * t) * 40;
      const shrink = 1 - smooth(span(local, 0.58, 0.68)) * 0.7;
      file.style.display = 'flex';
      file.style.opacity = shrink < 0.4 ? shrink / 0.4 : 1;
      file.style.transform = `translate(${x - 37}px, ${y - 28}px) scale(${shrink}) rotate(${(1 - t) * -4}deg)`;
    } else {
      file.style.display = 'none';
    }
    notch.setArmed(step === 6 && local > 0.48 && local < 0.7);

    // 맡긴 사진: 스크린샷이 꽂히면 한 장, 파일을 맡기면 두 장
    const cards = [];
    if (step > 5 || (shooting && flyT >= 1)) cards.push(SHOT);
    if (step === 6 && local >= 0.68) cards.push(FILE);
    if (p >= STEPS) cards.splice(0, cards.length, SHOT, FILE);
    shelf.set(cards);
    stage.querySelector('#story-shelf').style.opacity = notch.state === 'drop' || notch.state === 'expanded' ? 0 : 1;
  };
  return draw;
}

/* ───────── 스크롤하면 떠오르는 글 ─────────
   한 번만 나타나는 게 아니라 스크롤 위치에 붙어 있다. 올리면 다시 가라앉는다. */
function fades() {
  const items = [...document.querySelectorAll('.fade')];
  return () => {
    const h = window.innerHeight;
    for (const el of items) {
      const top = el.getBoundingClientRect().top;
      const t = smooth(span(h - top, h * 0.04, h * 0.32));
      el.style.opacity = t.toFixed(3);
      el.style.transform = `translateY(${(1 - t) * 34}px)`;
    }
  };
}

/* ───────── 둘 중 하나 고르기 ───────── */
function segmented(root, onSelect, initialTab) {
  if (!root) return;
  const tabs = [...root.querySelectorAll('[role="tab"]')];
  const thumb = root.querySelector('.segmented-thumb');
  initialTab ??= tabs.find((tab) => tab.getAttribute('aria-selected') === 'true');
  const x = new Spring(initialTab.offsetLeft - 3, { damping: 0.86, response: 0.32 });
  const draw = () => { thumb.style.transform = `translateX(${x.value}px)`; };
  const run = animator([x], draw);
  const markSelected = (tab) => {
    tabs.forEach((t) => {
      t.setAttribute('aria-selected', String(t === tab));
      t.tabIndex = t === tab ? 0 : -1;
    });
  };
  const select = (tab) => {
    if (tab.getAttribute('aria-selected') === 'true') return;
    markSelected(tab);
    x.to(tab.offsetLeft - 3);
    if (reduceMotion.matches) {
      x.value = x.target;
      x.velocity = 0;
      draw();
    } else {
      run();
    }
    onSelect(tab);
  };
  markSelected(initialTab);
  draw();
  tabs.forEach((tab) => {
    tab.addEventListener('pointerdown', (e) => { if (e.button === 0) select(tab); });
    tab.addEventListener('click', () => select(tab));
  });
  tabs.forEach((tab) => tab.addEventListener('keydown', (e) => {
    const index = tabs.indexOf(tab);
    const next = {
      ArrowRight: tabs[(index + 1) % tabs.length],
      ArrowLeft: tabs[(index + tabs.length - 1) % tabs.length],
      Home: tabs[0],
      End: tabs[tabs.length - 1],
    }[e.key];
    if (!next) return;
    e.preventDefault();
    next.focus();
    select(next);
  }));
}

function pickers() {
  const osPanels = document.getElementById('os-panels');
  const initialOS = document.getElementById(/Windows/i.test(navigator.userAgent) ? 'tab-win' : 'tab-mac');
  const showPanel = (tab) => {
    const panelId = tab.getAttribute('aria-controls');
    for (const panel of osPanels.children) panel.inert = panel.id !== panelId;
  };
  showPanel(initialOS);
  segmented(document.getElementById('os-tabs'), (tab) => {
    osPanels.classList.add('is-animated');
    showPanel(tab);
  }, initialOS);

  const video = document.getElementById('intro-video');
  segmented(document.getElementById('intro-tabs'), (tab) => {
    if (video.getAttribute('src') === tab.dataset.src) return;
    video.src = tab.dataset.src;
    video.play().catch(() => {});
  });
  new IntersectionObserver(([entry]) => {
    if (entry.isIntersecting) {
      video.preload = 'auto';
      video.play().catch(() => {});
    } else {
      video.pause();
    }
  }, { threshold: 0.3 }).observe(video);
}

/* ───────── 복사 ───────── */
function copyButtons() {
  document.querySelectorAll('[data-copy]').forEach((button) => {
    button.addEventListener('click', async () => {
      const text = document.getElementById(button.dataset.copy).textContent;
      try {
        await navigator.clipboard.writeText(text);
        button.textContent = '복사됨';
        button.classList.add('done');
      } catch {
        button.textContent = '직접 복사해 주세요';
      }
      setTimeout(() => {
        button.textContent = '복사';
        button.classList.remove('done');
      }, 1600);
    });
  });
}

/* ───────── 최신 릴리즈 (OS별 최신 파일 탐색) ───────── */
async function latestRelease() {
  try {
    const res = await fetch('https://api.github.com/repos/sleeeppy/mochinotch/releases?per_page=30', {
      headers: { Accept: 'application/vnd.github+json' },
    });
    if (!res.ok) return;
    const releases = await res.json();
    if (!Array.isArray(releases)) return;
    const stable = releases.filter((r) => !r.draft && !r.prerelease);
    const dmg = stable
      .filter((r) => !/^win(dows)?-/i.test(r.tag_name || ''))
      .map((r) => r.assets?.find((a) => a.name.endsWith('.dmg')))
      .find(Boolean);
    const exe = stable
      .filter((r) => !/^mac(os)?-/i.test(r.tag_name || ''))
      .map((r) => r.assets?.find((a) => /setup\.exe$/i.test(a.name)))
      .find(Boolean);
    document.querySelectorAll('[data-download="mac"]').forEach((a) => {
      if (dmg) a.href = dmg.browser_download_url;
    });
    document.querySelectorAll('[data-download="win"]').forEach((a) => {
      if (exe) a.href = exe.browser_download_url;
    });
  } catch {
    // 막혀 있으면 릴리즈 페이지로 간다
  }
}


/* ───────── 시계 ───────── */
function clocks() {
  const els = [...document.querySelectorAll('.clock')];
  const tick = () => {
    const text = new Intl.DateTimeFormat('ko', { hour: 'numeric', minute: '2-digit' }).format(new Date());
    els.forEach((el) => { el.textContent = text; });
  };
  tick();
  setInterval(tick, 30_000);
}

/* ───────── 다운로드 바로가기 ───────── */
function downloadNavigation() {
  const section = document.getElementById('download');
  let frame = 0;
  const stop = () => {
    cancelAnimationFrame(frame);
    frame = 0;
  };
  const go = (event) => {
    const modified = event.metaKey || event.ctrlKey || event.shiftKey || event.altKey;
    if (event.defaultPrevented || event.button !== 0 || event.detail === 0 || modified || reduceMotion.matches) return;
    event.preventDefault();
    stop();
    if (location.hash !== '#download') history.pushState(null, '', '#download');

    const from = window.scrollY;
    const margin = parseFloat(getComputedStyle(section).scrollMarginTop);
    const destination = () => clamp(
      section.getBoundingClientRect().top + window.scrollY - margin,
      0,
      document.documentElement.scrollHeight - window.innerHeight,
    );
    const distance = Math.abs(destination() - from);
    const duration = distance < 1 ? 0 : clamp(distance / window.innerHeight * 82, 200, 1050);
    const start = performance.now();
    const tick = (now) => {
      const progress = reduceMotion.matches || duration === 0 ? 1 : clamp((now - start) / duration);
      window.scrollTo({ top: lerp(from, destination(), smooth(progress)), behavior: 'instant' });
      frame = progress < 1 ? requestAnimationFrame(tick) : 0;
    };
    frame = requestAnimationFrame(tick);
  };

  document.querySelectorAll('a[href="#download"]').forEach((link) => link.addEventListener('click', go));
  addEventListener('wheel', stop, { passive: true });
  addEventListener('pointerdown', stop, { passive: true });
  addEventListener('keydown', stop);
  addEventListener('popstate', stop);
}

const onScrollParts = [hero(), story(), fades()];
pickers();
copyButtons();
downloadNavigation();
latestRelease();
clocks();

// 스크롤은 프레임마다 한 번만 그린다
let ticking = false;
const onScroll = () => {
  if (ticking) return;
  ticking = true;
  requestAnimationFrame(() => {
    ticking = false;
    onScrollParts.forEach((draw) => draw());
  });
};
addEventListener('scroll', onScroll, { passive: true });
addEventListener('resize', onScroll);
onScroll();
