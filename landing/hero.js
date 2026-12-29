// One Blackcomb tab in the window under the mountain. It types an address into the bar, loads the page, then lands one
// real feature. Everything it shows is about Blackcomb.
document.addEventListener('DOMContentLoaded', function () {
  var wall = document.getElementById('bwall'); if (!wall) return;
  var still = matchMedia('(prefers-reduced-motion: reduce)').matches;
  var n = 1;
  var LOCK = '<svg viewBox="0 0 12 12"><path d="M3 5V4a3 3 0 0 1 6 0v1h.5a.5.5 0 0 1 .5.5v5a.5.5 0 0 1-.5.5h-7a.5.5 0 0 1-.5-.5v-5a.5.5 0 0 1 .5-.5zm1.5 0h3V4a1.5 1.5 0 0 0-3 0z"/></svg>';
  // Everything in the tab is about Blackcomb itself. A fifth field names a live three.js scene that fills the page.
  var SITES = [
    ['blackcomb.jaybulb.com', 'Blackcomb', 'home', 'Tracker blocking is on'],
    ['12*(3+4)', 'Answer', 'answer', 'Worked out on your device'],
    ['demo: Blackcomb Peak in 3D', 'Blackcomb Peak', '2,436 m, drawn live with WebGL', 'Running on WebKit', 'peak'],
    ['blackcomb: reading list', 'Reading List', 'reading', 'Reading aloud'],
    ['blackcomb: float', 'Float', 'float', 'Shift-Command-F'],
    ['blackcomb: pair', 'Pair', 'pair', 'Two pages, one window'],
    ['private tab', 'New private tab', 'private', 'Private: nothing saved'],
    ['blackcomb.jaybulb.com/support.html', 'Support', 'support', 'Saved to Reading List'],
    ['github.com/nulljosh/blackcomb', 'nulljosh/blackcomb', 'repo', 'Saved to Reading List']
  ];
  // Each kind of page, as [tag, class, text or children].
  var PEAK = ['div', 'pic', [['i'], ['i'], ['i']]];
  var rows = function (cls, list) { return list.map(function (r) { return ['div', cls, [['b', '', r[0]], ['span', '', r[1]]]]; }); };
  var PAGES = {
    home: function (t) { return [['div', 'mast', t], ['div', 'cols', [['div', '', [PEAK, ['h4', '', 'A browser, up high.'], ['p', '', 'Free and open source, for Mac, iPhone and iPad. No account and no ads.']]],
      ['div', '', rows('story', [['Float a page above your apps', 'Mac'], ['Two pages in one window', 'iPhone and iPad'], ['Read it later, with no connection', 'Everywhere']])]]]]; },
    answer: function () { return [['div', 'big', '= 84'], ['p', '', 'Type a sum or a line of JavaScript and the answer shows under the address bar.']].concat(rows('post', [['Math.sqrt(2436)', '= 49.35585071701227'], ['2**32', '= 4294967296']])); },
    reading: function (t) { return [['h4', 'rule', t]].concat(rows('post', [['How Float works', 'Saved, reads with no connection'], ['Two pages at once with Pair', 'Saved, reads with no connection'], ['What is new in Blackcomb 2.0', 'Reading aloud'], ['Why it is named after a mountain', 'Saved, reads with no connection']])); },
    float: function (t) { return [['h4', 'rule', t], ['p', '', 'The page pops into a small window that stays above every app, on every Space.']].concat(rows('post', [['See-through', 'Anywhere from 20 to 100 percent'], ['Click-through', 'Clicks pass to whatever is under it'], ['Menu bar', 'Change it or close it from there']])); },
    pair: function (t) { return [['h4', 'rule', t], ['div', 'panes', [['div', 'pane', [['span', '', 'blackcomb.jaybulb.com'], ['b', '', 'The browser'], ['p', '', 'Side by side on iPad and in landscape.']]],
      ['div', 'pane', [['span', '', 'github.com/nulljosh/blackcomb'], ['b', '', 'The source'], ['p', '', 'Stacked on an upright iPhone. Drag the divider.']]]]]]; },
    support: function (t) { return [['h4', 'rule', t]].concat(rows('post', [['How do I save a page?', 'Tap the star next to the address.'], ['Where is my history?', 'The ellipsis menu, then History.'], ['How do I clear it all?', 'Close Tabs and Clear Data, in one step.'], ['Something broken?', 'Write to info@jaybulb.com.']])); },
    repo: function (t) { return [['h4', 'rule', t]].concat(rows('file', [['ios/App', 'The app and its own JavaScript engine'], ['landing', 'This page and its mountain'], ['worker', 'Search demo'], ['LICENSE', 'Apache 2.0'], ['README.md', 'Version 2.0']])); },
    private: function () { return [['div', 'shade', [['h4', '', 'This tab keeps nothing'], ['p', '', 'No history, no cookies left behind. Close it and it is gone.']]]]; }
  };
  var el = function (t, c, x) { var e = document.createElement(t); if (c) e.className = c; if (x != null) e.textContent = x; return e; };
  var build = function (into, d) { var e = into.appendChild(el(d[0], d[1])); if (typeof d[2] === 'string') e.textContent = d[2]; else (d[2] || []).forEach(function (c) { build(e, c); }); };
  var paused = false;
  document.addEventListener('blackcomb:pause', function (e) { paused = e.detail; });
  var wait = function (ms) { return new Promise(function (r) { setTimeout(function held() { if (paused) setTimeout(held, 200); else r(); }, still ? 0 : ms); }); };
  // One WebGL canvas for all the scenes. If three.js or WebGL is unavailable, the page keeps its placeholder lines.
  var cv = el('canvas', 'bk-3d'), cur = null, paint = function () {};
  import('https://cdn.jsdelivr.net/npm/three@0.170.0/build/three.module.min.js').then(function (T) {
    var gl = new T.WebGLRenderer({ canvas: cv, alpha: true, antialias: true });
    var dpr = Math.min(devicePixelRatio, 2); gl.setPixelRatio(dpr);
    var cam = new T.PerspectiveCamera(60, 1, .1, 100); cam.position.z = 6;
    var color = getComputedStyle(document.documentElement).getPropertyValue('--accent').trim();
    var wire = new T.MeshBasicMaterial({ color: color, wireframe: true, transparent: true, opacity: .6 });
    // Blackcomb as a wire mesh: the summit, its shoulder and the gullies between them.
    var land = new T.PlaneGeometry(12, 12, 96, 96).rotateX(-Math.PI / 2), p = land.attributes.position;
    for (var v = 0; v < p.count; v++) {
      var x = p.getX(v), z = p.getZ(v), summit = 3.4 * Math.exp(-(x * x + z * z) / 5), shoulder = 1.6 * Math.exp(-((x - 2.6) * (x - 2.6) + (z + 1) * (z + 1)) / 2.2);
      p.setY(v, summit + shoulder + (Math.sin(x * 2.3 + z) * Math.cos(z * 2.9) + Math.sin(x * 5 - z * 4) * .4) * .22 * (.4 + summit * .4));
    }
    var SCENES = { peak: [new T.Mesh(land, wire), .32] };
    SCENES.peak[0].position.y = -1.7;
    paint = function (ms) {
      var w = cv.clientWidth, h = cv.clientHeight;
      var box = cv.getBoundingClientRect();
      if (!cur || !w || !h || box.bottom < 0 || box.top > innerHeight) return;
      if (cv.width !== Math.floor(w * dpr) || cv.height !== Math.floor(h * dpr)) { gl.setSize(w, h, false); cam.aspect = w / h; cam.updateProjectionMatrix(); }
      var m = SCENES[cur][0]; m.rotation.set(SCENES[cur][1], (ms || 0) * .00025, 0); gl.render(m, cam);
    };
    wall.classList.add('gl');
    if (still) { paint(); addEventListener('resize', function () { paint(); }); }
    else requestAnimationFrame(function loop(ms) { if (!paused) paint(ms); requestAnimationFrame(loop); });
  }).catch(function () {});
  for (var i = 0; i < n; i++) (function (i) {
    var a = wall.appendChild(el('div', 'bk')), bar = a.appendChild(el('div', 'bk-bar')), load = a.appendChild(el('div', 'bk-load'));
    var pg = a.appendChild(el('div', 'bk-pg')), pill = (a.appendChild(cv), a.appendChild(el('div', 'bk-pill'))), k = i;
    function play(first) {
      var s = SITES[k % SITES.length]; k += n;
      var priv = s[0] === 'private tab';
      a.className = 'bk' + (s[4] ? ' three' : ''); cur = s[4] || null; if (still) paint(); bar.className = 'bk-bar' + (priv ? ' priv' : ''); bar.innerHTML = priv ? '' : LOCK;
      var url = bar.appendChild(el('span')); load.className = 'bk-load'; load.style.transform = 'scaleX(0)';
      pg.textContent = ''; pg.className = 'bk-pg' + (s[4] ? '' : ' k-' + s[2]);
      (s[4] ? [['b', '', s[1]], ['span', '', s[2]]] : PAGES[s[2]](s[1])).forEach(function (d) { build(pg, d); });
      pill.textContent = s[3];
      var text = priv ? 'Private' : s[0];
      if (still || first) { url.textContent = text; load.className = 'bk-load done'; a.classList.add('loaded', 'done'); return wait(first ? 2600 + i * 400 : 0); }
      return text.split('').reduce(function (q, ch, c) { return q.then(function () { url.textContent = text.slice(0, c + 1); return wait(28); }); }, wait(120))
        .then(function () { load.style.transform = 'scaleX(1)'; return wait(380); })
        .then(function () { load.className = 'bk-load done'; a.classList.add('loaded'); return wait(700); })
        .then(function () { a.classList.add('done'); return wait(s[4] ? 6000 : 3400); });
    }
    if (still) play(); else play(true).then(function loop() { return play().then(loop); });
  })(i);
});

// Snow: if it is snowing at Whistler right now (Open-Meteo, no key), let it fall over the hero and say so. Nothing otherwise.
(function () {
  var hero = document.getElementById('hero'); if (!hero) return;
  fetch('https://api.open-meteo.com/v1/forecast?latitude=50.1163&longitude=-122.9574&current=temperature_2m,weather_code')
    .then(function (r) { return r.json(); })
    .then(function (d) {
      var c = d.current, snow = [71, 73, 75, 77, 85, 86].indexOf(c.weather_code) > -1;
      if (!snow) return;
      var note = document.createElement('p'); note.className = 'snow-note';
      note.textContent = 'Snowing in Whistler now, ' + Math.round(c.temperature_2m) + '°C';
      hero.querySelector('.copy').appendChild(note);
      if (matchMedia('(prefers-reduced-motion: reduce)').matches) return;
      var box = document.createElement('div'); box.className = 'snowfall'; box.setAttribute('aria-hidden', 'true');
      for (var i = 0; i < 60; i++) {
        var f = document.createElement('i');
        f.style.cssText = 'left:' + Math.random() * 100 + '%;width:' + (3 + Math.random() * 4) + 'px;height:' + (3 + Math.random() * 4) + 'px;animation-duration:' + (6 + Math.random() * 8) + 's;animation-delay:-' + Math.random() * 12 + 's';
        box.appendChild(f);
      }
      hero.appendChild(box);
    }).catch(function () {});
})();
