// Footer band: Blackcomb's things in a row (the peaks, a pine, the sun, a snowflake, the globe, the shield), cut like a line
// engraving in plain 2D canvas. Faint rules run across the band; inside the glyphs they thicken, and thicken again on
// the edge facing away from the light, so the glyphs look cut into the page. Drawn once per size and theme.
// ponytail: was a WebGL shader with a drifting light; it rendered as a black box on iPhone, so it is static now.
(function () {
  var band = document.querySelector('.word-band'), canvas = band && band.querySelector('canvas');
  if (!canvas) return;

  function tri(c, pts) { c.beginPath(); c.moveTo(pts[0], pts[1]); for (var i = 2; i < pts.length; i += 2) c.lineTo(pts[i], pts[i + 1]); c.closePath(); c.fill(); }
  function cut(c, width, draw) { c.save(); c.globalCompositeOperation = 'destination-out'; c.lineWidth = width; c.lineCap = 'round'; c.beginPath(); draw(); c.stroke(); c.restore(); }

  // Each glyph is drawn white on a 100 unit square.
  var GLYPHS = [
    function (c) { // the two peaks, with the snow line cut in
      tri(c, [4, 84, 40, 14, 76, 84]); tri(c, [56, 84, 76, 40, 96, 84]);
      cut(c, 4, function () { c.moveTo(27, 39); c.lineTo(37, 47); c.lineTo(44, 38); c.lineTo(53, 40); });
    },
    function (c) { // pine
      tri(c, [50, 6, 74, 50, 26, 50]); tri(c, [50, 28, 82, 80, 18, 80]); c.fillRect(45, 80, 10, 14);
    },
    function (c) { // sun behind the ridge
      c.beginPath(); c.arc(50, 62, 20, Math.PI, 0); c.fill();
      c.lineWidth = 6; c.lineCap = 'round';
      for (var i = 0; i < 5; i++) { var a = Math.PI + i * Math.PI / 4; c.beginPath(); c.moveTo(50 + Math.cos(a) * 30, 62 + Math.sin(a) * 30); c.lineTo(50 + Math.cos(a) * 42, 62 + Math.sin(a) * 42); c.stroke(); }
      c.beginPath(); c.moveTo(8, 72); c.lineTo(92, 72); c.stroke();
    },
    function (c) { // snowflake
      c.lineWidth = 6; c.lineCap = 'round';
      for (var i = 0; i < 6; i++) {
        c.save(); c.translate(50, 50); c.rotate(i * Math.PI / 3);
        c.beginPath(); c.moveTo(0, 0); c.lineTo(0, -40); c.moveTo(0, -24); c.lineTo(10, -34); c.moveTo(0, -24); c.lineTo(-10, -34); c.stroke(); c.restore();
      }
    },
    function (c) { // globe
      c.lineWidth = 6; c.beginPath(); c.arc(50, 50, 36, 0, 7); c.stroke();
      c.beginPath(); c.ellipse(50, 50, 16, 36, 0, 0, 7); c.stroke();
      c.beginPath(); c.moveTo(14, 50); c.lineTo(86, 50); c.stroke();
    },
    function (c) { // shield: tracker blocking
      c.beginPath(); c.moveTo(50, 8); c.lineTo(84, 20); c.quadraticCurveTo(84, 70, 50, 92); c.quadraticCurveTo(16, 70, 16, 20); c.closePath(); c.fill();
      cut(c, 8, function () { c.moveTo(34, 48); c.lineTo(46, 60); c.lineTo(67, 37); });
    }
  ];
  // Lays the glyphs out evenly across a w by h 2D context, in the given colour: one row, or two on a narrow band.
  function grid(w, h) {
    var n = GLYPHS.length, rows = w < h * 3 ? 2 : 1, per = Math.ceil(n / rows);
    return { rows: rows, per: per, cell: Math.min(h / rows * 0.86, w / per) };
  }
  function paint(c, w, h, colour) {
    var g = grid(w, h), gap = (w - g.cell * g.per) / g.per, rowH = h / g.rows;
    GLYPHS.forEach(function (draw, i) {
      var col = i % g.per, row = Math.floor(i / g.per);
      c.save(); c.translate(gap / 2 + col * (g.cell + gap), row * rowH + (rowH - g.cell) / 2 + rowH * 0.04); c.scale(g.cell / 100, g.cell / 100);
      c.fillStyle = c.strokeStyle = colour; draw(c); c.restore();
    });
  }

  var ctx = canvas.getContext('2d');
  if (!ctx) return;
  function layer(w, h) { var c = document.createElement('canvas'); c.width = w; c.height = h; return c; }
  // Horizontal rules `t` px thick, one every `pitch` px, kept only where `mask` is drawn (everywhere when null).
  function rules(w, h, pitch, t, colour, mask) {
    var c = layer(w, h), x = c.getContext('2d');
    x.fillStyle = colour;
    for (var y = 0; y < h; y += pitch) x.fillRect(0, Math.round(y + (pitch - t) / 2), w, Math.max(1, Math.round(t)));
    if (mask) { x.globalCompositeOperation = 'destination-in'; x.drawImage(mask, 0, 0); }
    return c;
  }
  var drawnW = 0;
  function draw() {
    var dpr = Math.min(window.devicePixelRatio || 1, 2), w = Math.round(canvas.clientWidth * dpr), h = Math.round(canvas.clientHeight * dpr);
    if (!w || !h) return;
    drawnW = w; canvas.width = w; canvas.height = h;
    var colour = getComputedStyle(band).color, pitch = Math.min(5 * dpr, Math.max(3 * dpr, grid(w, h).cell / 22)), s = Math.max(2, h * 0.014);
    var glyphs = layer(w, h); paint(glyphs.getContext('2d'), w, h, '#fff');
    // the shadow side: glyph pixels whose neighbour down and right is outside the glyph (light from the top left)
    var shade = layer(w, h), sc = shade.getContext('2d');
    sc.drawImage(glyphs, 0, 0); sc.globalCompositeOperation = 'destination-out'; sc.drawImage(glyphs, -s, -s);
    ctx.globalAlpha = 0.28; ctx.drawImage(rules(w, h, pitch, dpr * 0.75, colour, null), 0, 0);
    ctx.globalAlpha = 1; ctx.drawImage(rules(w, h, pitch, pitch * 0.32, colour, glyphs), 0, 0);
    ctx.drawImage(rules(w, h, pitch, pitch * 0.6, colour, shade), 0, 0);
    // fade out toward the legal line
    var g = ctx.createLinearGradient(0, h * 0.88, 0, h);
    g.addColorStop(0, '#000'); g.addColorStop(1, 'rgba(0,0,0,0)');
    ctx.globalCompositeOperation = 'destination-in'; ctx.fillStyle = g; ctx.fillRect(0, 0, w, h);
    ctx.globalCompositeOperation = 'source-over';
  }
  draw();
  // iOS fires resize as the toolbar slides; only a width change needs a redraw
  window.addEventListener('resize', function () { if (Math.round(canvas.clientWidth * Math.min(window.devicePixelRatio || 1, 2)) !== drawnW) draw(); });
  matchMedia('(prefers-color-scheme: dark)').addEventListener('change', draw);
})();
