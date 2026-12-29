// One Blackcomb tab in the window under the mountain. It types an address into the bar, loads the page, then lands one
// real feature, a different one each visit: tracker blocking, reading list, read aloud, private tab, find in page.
document.addEventListener('DOMContentLoaded', function () {
  var wall = document.getElementById('bwall'); if (!wall) return;
  var still = matchMedia('(prefers-reduced-motion: reduce)').matches;
  var n = 1;
  var LOCK = '<svg viewBox="0 0 12 12"><path d="M3 5V4a3 3 0 0 1 6 0v1h.5a.5.5 0 0 1 .5.5v5a.5.5 0 0 1-.5.5h-7a.5.5 0 0 1-.5-.5v-5a.5.5 0 0 1 .5-.5zm1.5 0h3V4a1.5 1.5 0 0 0-3 0z"/></svg>';
  // A fifth field names a live three.js scene that fills the page.
  // Made-up sites with their own words, so nobody else's pages or names are copied. A fifth field names a 3D scene.
  var SITES = [
    ['dailysummit.example', 'The Daily Summit', 'news', '31 trackers blocked'],
    ['demo: three.js galaxy', 'Galaxy, 20,000 stars', 'Demo scene, three.js', 'Saved to Reading List', 'galaxy'],
    ['demo: three.js terrain', 'Endless terrain', 'Demo scene, three.js', 'Saved to Reading List', 'terrain'],
    ['peakpedia.example/Blackcomb', 'Blackcomb Peak', 'wiki', 'Reading aloud, 4 min'],
    ['treeline.example', 'Treeline', 'forum', '3 matches for "snow"'],
    ['demo: three.js torus knot', 'Torus knot', 'Demo scene, three.js', 'Saved to Reading List', 'knot'],
    ['private tab', 'New private tab', 'private', 'Private: nothing saved'],
    ['liftreport.example', 'Lift report', 'lifts', '12 trackers blocked'],
    ['github.com/nulljosh/blackcomb', 'nulljosh/blackcomb', 'repo', 'Saved to Reading List']
  ];
  // Each kind of page, as [tag, class, text or children].
  var PEAK = ['div', 'pic', [['i'], ['i'], ['i']]];
  var rows = function (cls, list) { return list.map(function (r) { return ['div', cls, [['b', '', r[0]], ['span', '', r[1]]]]; }); };
  var PAGES = {
    news: function (t) { return [['div', 'mast', t], ['div', 'cols', [['div', '', [PEAK, ['h4', '', 'First snow settles on the upper mountain'], ['p', '', 'Thirty centimetres fell overnight, and the early crowd was on the first chair before eight.']]],
      ['div', '', rows('story', [['Village lights go up this weekend', 'Town'], ['A quieter way up through the trees', 'Trails'], ['Why the valley fog stays till noon', 'Weather']])]]]]; },
    wiki: function (t) { return [['h4', 'rule', t], ['div', 'cols', [['div', '', [['p', '', 'Blackcomb is a mountain above Whistler, British Columbia. Its glacier sits near the top, and a gondola links it to the mountain across the valley.'], ['p', '', 'The long runs drop through open bowls into the forest and end in the village.']]],
      ['div', 'facts', [PEAK, ['span', '', 'Coast Mountains'], ['span', '', 'British Columbia']]]]]]; },
    forum: function (t) { return [['div', 'mast warm', t]].concat(rows('post', [['How deep is the snow at the top today?', '84 points, 31 comments'], ['I mapped every bench on the valley trail', '212 points, 47 comments'], ['Show: a tiny browser for big mountains', '156 points, 62 comments'], ['Best wax for wet snow?', '39 points, 18 comments']])); },
    lifts: function (t) { return [['h4', 'rule', t]].concat(rows('lift open', [['Village Gondola', 'Open'], ['Glacier Chair', 'Open'], ['Ridge Express', 'Open']]), rows('lift', [['Summit T-bar', 'Wind hold']])); },
    repo: function (t) { return [['h4', 'rule', t]].concat(rows('file', [['ios/App', 'Own JavaScript engine'], ['landing', 'The mountains move'], ['worker', 'Search demo'], ['LICENSE', 'Apache 2.0'], ['README.md', 'Version 2.0']])); },
    private: function () { return [['div', 'shade', [['h4', '', 'This tab keeps nothing'], ['p', '', 'No history, no cookies left behind. Close it and it is gone.']]]]; }
  };
  var el = function (t, c, x) { var e = document.createElement(t); if (c) e.className = c; if (x != null) e.textContent = x; return e; };
  var build = function (into, d) { var e = into.appendChild(el(d[0], d[1])); if (typeof d[2] === 'string') e.textContent = d[2]; else (d[2] || []).forEach(function (c) { build(e, c); }); };
  var wait = function (ms) { return new Promise(function (r) { setTimeout(r, still ? 0 : ms); }); };
  // One WebGL canvas for all the scenes. If three.js or WebGL is unavailable, the page keeps its placeholder lines.
  var cv = el('canvas', 'bk-3d'), cur = null, paint = function () {};
  import('https://cdn.jsdelivr.net/npm/three@0.170.0/build/three.module.min.js').then(function (T) {
    var gl = new T.WebGLRenderer({ canvas: cv, alpha: true, antialias: true });
    var dpr = Math.min(devicePixelRatio, 2); gl.setPixelRatio(dpr);
    var cam = new T.PerspectiveCamera(60, 1, .1, 100); cam.position.z = 6;
    var color = getComputedStyle(document.documentElement).getPropertyValue('--accent').trim();
    var wire = new T.MeshBasicMaterial({ color: color, wireframe: true, transparent: true, opacity: .6 });
    var stars = new Float32Array(60000);
    for (var s = 0; s < 20000; s++) {
      var r = Math.random() * 6, t = (s % 5) * Math.PI * .4 + r * .9 + Math.random() * .5;
      stars.set([Math.cos(t) * r, (Math.random() - .5) * (6.5 - r) * .2, Math.sin(t) * r], s * 3);
    }
    var sg = new T.BufferGeometry(); sg.setAttribute('position', new T.BufferAttribute(stars, 3));
    var land = new T.PlaneGeometry(14, 14, 90, 90).rotateX(-Math.PI / 2), p = land.attributes.position;
    for (var v = 0; v < p.count; v++) p.setY(v, Math.sin(p.getX(v) * 1.3) * Math.cos(p.getZ(v) * 1.1) + Math.sin(p.getX(v) * 3 + p.getZ(v) * 2) * .25);
    var SCENES = {
      galaxy: [new T.Points(sg, new T.PointsMaterial({ color: color, size: .035 })), .9],
      terrain: [new T.Mesh(land, wire), .5],
      knot: [new T.Mesh(new T.TorusKnotGeometry(2.4, .7, 220, 32, 2, 5), wire), .3]
    };
    paint = function (ms) {
      var w = cv.clientWidth, h = cv.clientHeight;
      var box = cv.getBoundingClientRect();
      if (!cur || !w || !h || box.bottom < 0 || box.top > innerHeight) return;
      if (cv.width !== Math.floor(w * dpr) || cv.height !== Math.floor(h * dpr)) { gl.setSize(w, h, false); cam.aspect = w / h; cam.updateProjectionMatrix(); }
      var m = SCENES[cur][0]; m.rotation.set(SCENES[cur][1], (ms || 0) * .00025, 0); gl.render(m, cam);
    };
    wall.classList.add('gl');
    if (still) { paint(); addEventListener('resize', function () { paint(); }); }
    else requestAnimationFrame(function loop(ms) { paint(ms); requestAnimationFrame(loop); });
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
