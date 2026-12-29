// The mountains answer back. Pines lean in the wind, a tap sends a skier down, a sideways drag turns the day, and the
// Peak 2 Peak gondola crosses the footer. All of it is drawn into the page's own SVG, and only moves while on screen.
(function () {
  var NS = 'http://www.w3.org/2000/svg';
  var still = matchMedia('(prefers-reduced-motion: reduce)').matches;
  var dark = matchMedia('(prefers-color-scheme: dark)').matches;
  var scenes = [], frame = 0, last = 0, paused = false;

  function clamp(v, a, b) { return v < a ? a : v > b ? b : v; }
  function make(tag, attrs, parent, before) {
    var e = document.createElementNS(NS, tag);
    for (var k in attrs) e.setAttribute(k, attrs[k]);
    if (parent) parent.insertBefore(e, before || null);
    return e;
  }
  function mix(a, b, t) {
    var x = parseInt(a.slice(1), 16), y = parseInt(b.slice(1), 16), out = 0;
    for (var s = 16; s >= 0; s -= 8) out |= Math.round(((x >> s) & 255) * (1 - t) + ((y >> s) & 255) * t) << s;
    return '#' + (0x1000000 + out).toString(16).slice(1);
  }
  function point(node, e) {
    var m = node.getScreenCTM();
    return m ? new DOMPoint(e.clientX, e.clientY).matrixTransform(m.inverse()) : null;
  }

  // ---- what both mountains share: pines that sway, skiers, and one animation loop ----
  function scene(svg, cfg) {
    var s = { svg: svg, cfg: cfg, on: false, skiers: [], wind: null, extra: [] };
    s.pines = [].filter.call(svg.querySelectorAll('path[fill="#0B2C5E"],path[fill="' + cfg.front + '"]'), function (p) {
      return p.getAttribute('d').indexOf('C') < 0;   // the ground is the one with a curve
    }).map(function (p) { var b = p.getBBox(); return { node: p, x: b.x + b.width / 2, base: b.y + b.height, lean: 0 }; });
    new IntersectionObserver(function (seen) { s.on = seen[seen.length - 1].isIntersecting; run(); if (s.on && s.seen) { s.seen(); s.seen = null; } }).observe(svg);
    scenes.push(s);
    return s;
  }

  function run() {
    if (!frame && !still && !paused && !document.hidden && scenes.some(function (s) { return s.on; })) frame = requestAnimationFrame(step);
  }
  function step(now) {
    var dt = last ? Math.min((now - last) / 1000, .05) : .016;
    last = now; frame = 0;
    scenes.forEach(function (s) { if (s.on) tick(s, dt, now / 1000); });
    run();
  }
  document.addEventListener('visibilitychange', function () { last = 0; run(); });
  document.addEventListener('blackcomb:pause', function (e) { paused = e.detail; if (paused) { cancelAnimationFrame(frame); frame = 0; } last = 0; run(); });

  function tick(s, dt, t) {
    var ease = Math.min(1, dt * 7);
    s.pines.forEach(function (p) {
      var lean = Math.sin(t * 1.3 + p.x * .017) * 1.4, w = s.wind;
      if (w && w.y > p.base - 260) {
        var away = p.x - w.x;
        if (Math.abs(away) < 130) lean += (away < 0 ? -1 : 1) * (1 - Math.abs(away) / 130) * 11;
      }
      p.lean += (lean - p.lean) * ease;
      p.node.setAttribute('transform', 'rotate(' + p.lean.toFixed(2) + ' ' + p.x + ' ' + p.base + ')');
    });
    s.skiers = s.skiers.filter(function (k) { return glide(k, dt); });
    s.extra.forEach(function (move) { move(dt, t); });
  }

  // A run starts at the summit and carves through the place that was tapped.
  function ski(s, at) {
    if (!at || s.skiers.length > 5) return;
    var c = s.cfg, sx = c.summit[0], sy = c.summit[1];
    var through = clamp(at.y, sy + c.turn, c.end - 10), line = clamp((at.x - sx) / (through - sy), -c.left * .7, c.right * .7), d = '';
    for (var y = sy; y <= c.end; y += 3) {
      var down = y - sy, x = sx + line * down + Math.min(down * .22, c.turn * .42) * Math.sin((y - through) / c.turn * Math.PI);
      d += (d ? 'L' : 'M') + clamp(x, sx - c.left * down * .9, sx + c.right * down * .9).toFixed(1) + ' ' + y;
    }
    var matrix = c.slope.getScreenCTM(), size = clamp(30 / (matrix ? matrix.a : 1), 18, 70) * c.figure;
    var g = make('g', { 'pointer-events': 'none' }, c.slope, c.before);
    var track = make('path', { d: d, fill: 'none', stroke: '#2b4f93', 'stroke-opacity': .6, 'stroke-width': size * .14, 'stroke-linecap': 'round', 'stroke-linejoin': 'round' }, g);
    var fig = make('g', {}, g), ink = { fill: 'none', stroke: '#071F47', 'stroke-width': 2.8, 'stroke-linecap': 'round', 'stroke-linejoin': 'round' };
    make('path', Object.assign({ d: 'M-12 0 H11 L13 -2' }, ink), fig);
    make('path', Object.assign({ d: 'M-4 -1 L1 -7 L4 -1' }, ink), fig);
    make('path', { d: 'M1 -8 L3 -14', stroke: '#e5484d', 'stroke-width': 6, 'stroke-linecap': 'round' }, fig);
    make('circle', { cx: 4.5, cy: -19, r: 3.6, fill: '#071F47' }, fig);
    var k = { g: g, track: track, fig: fig, size: size / 24, length: track.getTotalLength(), u: 0, side: 0, spray: [], fade: 1 };
    track.setAttribute('stroke-dasharray', k.length + ' ' + k.length);
    if (still) {   // no movement asked for: show the whole line with the skier where you tapped
      place(k, clamp((through - sy) / (c.end - sy), 0, 1));
      setTimeout(function () { g.remove(); s.skiers.splice(s.skiers.indexOf(k), 1); }, 4000);
    } else place(k, 0);
    s.skiers.push(k);
    run();
  }
  function place(k, p) {
    var here = k.track.getPointAtLength(k.length * p), next = k.track.getPointAtLength(Math.min(k.length, k.length * p + 6));
    var dx = next.x - here.x, dy = next.y - here.y, side = dx < -.2 ? -1 : dx > .2 ? 1 : k.side || 1;
    var tilt = clamp(Math.atan2(dy, Math.abs(dx)) * 180 / Math.PI, 0, 42) * side;
    k.fig.setAttribute('transform', 'translate(' + here.x + ' ' + here.y + ') rotate(' + tilt + ') scale(' + side * k.size + ' ' + k.size + ')');
    if (!still) k.track.setAttribute('stroke-dashoffset', k.length * (1 - p));
    return { x: here.x, y: here.y, side: side };
  }
  function glide(k, dt) {
    if (still) return true;
    if (k.u < 1) {
      k.u = Math.min(1, k.u + dt / 3.2);
      var at = place(k, Math.pow(k.u, 1.35));
      if (k.side && at.side !== k.side) {   // a turn throws snow to the outside
        for (var i = 0; i < 9; i++) k.spray.push({ node: make('circle', { r: k.size * (1 + Math.random() * 1.8), fill: '#fff' }, k.g), x: at.x, y: at.y, vx: k.side * (20 + Math.random() * 90) * k.size, vy: -(20 + Math.random() * 70) * k.size, life: 1 });
      }
      k.side = at.side;
      if (k.u === 1) k.fig.remove();
    } else k.fade -= dt / 5;
    k.spray = k.spray.filter(function (f) {
      f.life -= dt * 1.8; f.vy += 160 * k.size * dt; f.x += f.vx * dt; f.y += f.vy * dt;
      if (f.life <= 0) { f.node.remove(); return false; }
      f.node.setAttribute('cx', f.x); f.node.setAttribute('cy', f.y); f.node.setAttribute('fill-opacity', f.life);
      return true;
    });
    k.track.setAttribute('stroke-opacity', .6 * Math.max(0, k.fade));
    if (k.fade > 0) return true;
    k.g.remove();
    return false;
  }

  // ---- the big mountain: time of day, stars, clouds, depth that follows the mouse ----
  function hero() {
    var head = document.getElementById('hero'), svg = head && head.querySelector('.scene');
    if (!svg) return;
    var layer = {};
    [].forEach.call(svg.querySelectorAll('.layer'), function (l) { layer[l.dataset.depth] = l; });
    var back = make('svg', { class: 'sky', viewBox: '0 0 1600 900', preserveAspectRatio: 'xMidYMax slice', 'aria-hidden': 'true' }, null);
    head.insertBefore(back, svg);
    back.appendChild(layer['.34']);
    back.appendChild(layer['.3']);
    var s = scene(svg, { summit: [800, 520], left: 1.15, right: .93, end: 868, turn: 78, figure: 1, front: '#071F47', slope: layer['.12'], before: null });

    // Sun and moon
    var glow = layer['.34'].querySelector('circle');
    var sun = make('circle', { cx: 1030, cy: 575, r: 34, fill: '#FFF0CF' }, layer['.34']);
    var moon = make('path', { d: 'M1214 150 a44 44 0 1 0 52 70 a36 36 0 0 1 -52 -70 Z', fill: '#EAF2FF', opacity: 0 }, layer['.3']);

    // Stars: the ten that are always there, and more that come out at night
    var stars = [].map.call(layer['.3'].querySelectorAll('circle'), function (n, i) { return { node: n, phase: i * 2.1, speed: 1 + (i % 4) * .5, night: false }; });
    var seed = 7, rand = function () { return (seed = (seed * 16807) % 2147483647) / 2147483647; };
    for (var i = 0; i < 150; i++) {
      var n = make('circle', { cx: Math.round(rand() * 1600), cy: Math.round(rand() * 1340) - 700, r: (1 + rand() * 1.6).toFixed(1), 'fill-opacity': 0 }, layer['.3']);
      stars.push({ node: n, phase: rand() * 6, speed: 1 + rand() * 2, night: true });
    }

    // Clouds drift behind the peaks
    var clouds = [[260, 596, 1.5, 9], [930, 512, 1, 14], [1380, 668, 1.9, 6]].map(function (c) {
      var node = make('path', { d: 'M0 40 C2 22 28 16 44 25 C52 -2 100 -4 112 22 C128 8 166 16 168 40 Z', fill: '#fff', 'fill-opacity': .17 }, back);
      var cloud = { node: node, x: c[0], y: c[1], size: c[2], speed: c[3] };
      node.setAttribute('transform', 'translate(' + c[0] + ' ' + c[1] + ') scale(' + c[2] + ')');
      return cloud;
    });

    // What darkens at night: the peaks and the far pines. The front ridge stays, so it still meets the page below.
    var shaded = [];
    [layer['.22'], layer['.12'], layer['.05']].forEach(function (g) {
      [].forEach.call(g.querySelectorAll('path[fill^="#"]'), function (p) { shaded.push([p, 'fill', p.getAttribute('fill')]); });
    });
    [].forEach.call(svg.querySelectorAll('#glow stop, #snow stop'), function (p) { shaded.push([p, 'stop-color', p.getAttribute('stop-color')]); });

    var SKY = [[0, '#020718', '#071a45', '#14306b'], [.25, '#0a2a6b', '#46679f', '#ffb38a'], [.5, '#0f3f8f', '#2f74c4', '#8fd0ff'],
      dark ? [.7, '#051236', '#123476', '#3d7ec6'] : [.7, '#0a2a6b', '#2b62ad', '#6fc0ff'], [.86, '#0a1f55', '#3a4f8c', '#ff9c73'], [1, '#020718', '#071a45', '#14306b']];
    var time = .7, starlight = 1, night = 0;
    function daylight(t) {
      time = t;
      var i = 1;
      while (SKY[i][0] < t) i++;
      var a = SKY[i - 1], b = SKY[i], f = (t - a[0]) / (b[0] - a[0]);
      head.style.background = Math.abs(t - .7) < .004 ? '' : 'linear-gradient(' + mix(a[1], b[1], f) + ',' + mix(a[2], b[2], f) + ' 46%,' + mix(a[3], b[3], f) + ')';
      night = clamp((Math.abs(t - .55) - .28) / .17, 0, 1);
      starlight = clamp(.15 + Math.abs(t - .5) * 4.25, .15, 1);
      var move = 'translate(' + (t - .7) * 900 + ' ' + -420 * (Math.sin(Math.PI * t) - Math.sin(Math.PI * .7)) + ')';
      glow.setAttribute('transform', move); sun.setAttribute('transform', move);
      glow.setAttribute('opacity', 1 - night);
      sun.setAttribute('fill', mix('#FFF0CF', '#FF9C73', clamp((Math.abs(t - .5) - .17) * 3.5, 0, 1)));
      moon.setAttribute('opacity', night);
      shaded.forEach(function (x) { x[0].setAttribute(x[1], mix(x[2], '#0a1840', night * .62)); });
      stars.forEach(function (x) { x.node.setAttribute('fill-opacity', x.night ? night * .9 : starlight); });
    }

    var lean = 0, want = 0;
    s.extra.push(function (dt, t) {
      stars.forEach(function (x) {
        var base = x.night ? night * .9 : starlight;
        if (base) x.node.setAttribute('fill-opacity', (base * (.68 + .32 * Math.sin(t * x.speed + x.phase))).toFixed(2));
      });
      clouds.forEach(function (c) {
        c.x += c.speed * dt;
        if (c.x > 1700) c.x = -320;
        c.node.setAttribute('transform', 'translate(' + c.x.toFixed(1) + ' ' + c.y + ') scale(' + c.size + ')');
      });
      lean += (want - lean) * Math.min(1, dt * 4);
      for (var depth in layer) layer[depth].style.setProperty('--x', (-lean * depth * 90).toFixed(1) + 'px');
    });

    var down = null;
    function end() { down = null; head.classList.remove('turning'); }
    head.addEventListener('pointerdown', function (e) {
      if (!e.button && !e.target.closest('a,button')) down = { x: e.clientX, y: e.clientY, time: time, drag: false };
    });
    head.addEventListener('pointermove', function (e) {
      s.wind = point(svg, e);
      if (e.pointerType === 'mouse') { want = e.clientX / innerWidth - .5; if (!e.buttons) end(); }
      if (!down) return;
      var dx = e.clientX - down.x, dy = e.clientY - down.y;
      if (!down.drag && Math.abs(dx) > 10 && Math.abs(dx) > Math.abs(dy)) { down.drag = true; head.setPointerCapture(e.pointerId); head.classList.add('turning'); }
      if (down.drag) daylight(clamp(down.time + dx / innerWidth * .9, 0, 1));
    });
    head.addEventListener('pointerup', function (e) {
      if (down && !down.drag && Math.hypot(e.clientX - down.x, e.clientY - down.y) < 10) ski(s, point(layer['.12'], e));
      end();
      if (e.pointerType !== 'mouse') s.wind = null;
    });
    head.addEventListener('pointercancel', function () { end(); s.wind = null; });
    head.addEventListener('pointerleave', function () { s.wind = null; want = 0; });
    document.addEventListener('blackcomb:ski', function () { ski(s, { x: 640 + Math.random() * 320, y: 700 + Math.random() * 90 }); });
    var hours = [.86, 0, .25, .5, .7], hour = 0;   // dusk, night, dawn, noon, and back to the afternoon it starts on
    document.addEventListener('blackcomb:turn', function () { daylight(hours[hour++ % hours.length]); });
    if (!still) s.seen = function () { setTimeout(function () { if (!s.skiers.length) ski(s, { x: 880, y: 735 }); }, 1600); };
  }

  // ---- the footer: the same mountain, small, with the gondola between its neighbours ----
  function footer() {
    var svg = document.querySelector('.foot-scene');
    if (!svg) return;
    var ground = [].filter.call(svg.querySelectorAll('path'), function (p) { return p.getAttribute('d').indexOf('C') > 0; })[0];
    var s = scene(svg, { summit: [800, 14], left: 1.38, right: 1.11, end: 240, turn: 34, figure: .85, front: '#051634', slope: svg, before: ground });

    make('path', { d: 'M415 110 Q800 262 1175 80', fill: 'none', stroke: '#CFE2FF', 'stroke-opacity': .6, 'stroke-width': 1.6 }, svg, ground);
    function cabin() {
      var g = make('g', {}, svg, ground);
      make('path', { d: 'M0 0 V11', stroke: '#CFE2FF', 'stroke-width': 2.4 }, g);
      make('rect', { x: -14, y: 10, width: 28, height: 19, rx: 7, fill: '#e5484d' }, g);
      make('rect', { x: -10, y: 14, width: 20, height: 7, rx: 2.5, fill: '#CFE2FF' }, g);
      return g;
    }
    var cabins = [cabin(), cabin()];
    function ride(u) {
      cabins.forEach(function (g, i) {
        var v = i ? 1 - u : u, q = 1 - v;
        g.setAttribute('transform', 'translate(' + (q * q * 415 + 2 * q * v * 800 + v * v * 1175).toFixed(1) + ' ' + (q * q * 110 + 2 * q * v * 262 + v * v * 80).toFixed(1) + ')');
      });
    }
    ride(.22);
    s.extra.push(function (dt, t) { ride(.5 - .46 * Math.cos(t * Math.PI / 11 + 1)); });

    svg.addEventListener('pointermove', function (e) { s.wind = point(svg, e); });
    svg.addEventListener('pointerleave', function () { s.wind = null; });
    var down = null;
    svg.addEventListener('pointerdown', function (e) { if (!e.button) down = { x: e.clientX, y: e.clientY }; });
    svg.addEventListener('pointerup', function (e) {
      if (down && Math.hypot(e.clientX - down.x, e.clientY - down.y) < 10) ski(s, point(svg, e));
      down = null;
      if (e.pointerType !== 'mouse') s.wind = null;
    });
  }

  hero();
  footer();
})();
