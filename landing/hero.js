// One Blackcomb tab in the window under the mountain. It types an address into the bar, loads the page, then lands one
// real feature, a different one each visit: tracker blocking, reading list, read aloud, private tab, find in page.
document.addEventListener('DOMContentLoaded', function () {
  var wall = document.getElementById('bwall'); if (!wall) return;
  var still = matchMedia('(prefers-reduced-motion: reduce)').matches;
  var n = 1;
  var LOCK = '<svg viewBox="0 0 12 12"><path d="M3 5V4a3 3 0 0 1 6 0v1h.5a.5.5 0 0 1 .5.5v5a.5.5 0 0 1-.5.5h-7a.5.5 0 0 1-.5-.5v-5a.5.5 0 0 1 .5-.5zm1.5 0h3V4a1.5 1.5 0 0 0-3 0z"/></svg>';
  // A fifth field names a live three.js scene that fills the page.
  var SITES = [
    ['demo: three.js galaxy', 'Galaxy, 20,000 stars', 'Demo scene, three.js', 'Saved to Reading List', 'galaxy'],
    ['en.wikipedia.org/wiki/Blackcomb_Peak', 'Blackcomb Peak', 'Wikipedia', '12 trackers blocked'],
    ['demo: three.js terrain', 'Endless terrain', 'Demo scene, three.js', 'Saved to Reading List', 'terrain'],
    ['webkit.org/blog', 'WebKit blog', 'webkit.org', 'Saved to Reading List'],
    ['demo: three.js torus knot', 'Torus knot', 'Demo scene, three.js', 'Saved to Reading List', 'knot'],
    ['news.ycombinator.com', 'Hacker News', 'news.ycombinator.com', '3 matches for "webkit"'],
    ['developer.apple.com/documentation/webkit', 'WebKit documentation', 'Apple Developer', 'Reading aloud, 6 min'],
    ['private tab', 'New private tab', 'Nothing is recorded', 'Private: nothing saved'],
    ['www.bbc.com/news', 'BBC News', 'bbc.com', '31 trackers blocked'],
    ['github.com/nulljosh/blackcomb', 'nulljosh/blackcomb', 'GitHub', 'Saved to Reading List'],
    ['www.whistlerblackcomb.com', 'Whistler Blackcomb', 'whistlerblackcomb.com', '18 trackers blocked'],
    ['en.wikipedia.org/wiki/WebKit', 'WebKit', 'Wikipedia', 'Reading aloud, 9 min']
  ];
  var el = function (t, c, x) { var e = document.createElement(t); if (c) e.className = c; if (x != null) e.textContent = x; return e; };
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
      pg.textContent = ''; pg.appendChild(el('b', '', s[1])); pg.appendChild(el('span', '', s[2])); for (var j = 0; j < 12; j++) pg.appendChild(el('i'));
      pill.textContent = s[3];
      var text = priv ? 'Private' : s[0];
      if (still || first) { url.textContent = text; load.className = 'bk-load done'; a.classList.add('loaded', 'done'); return wait(first ? 2600 + i * 400 : 0); }
      return text.split('').reduce(function (q, ch, c) { return q.then(function () { url.textContent = text.slice(0, c + 1); return wait(45); }); }, wait(300))
        .then(function () { load.style.transform = 'scaleX(1)'; return wait(900); })
        .then(function () { load.className = 'bk-load done'; a.classList.add('loaded'); return wait(900); })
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
