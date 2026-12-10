// Client-side search over /search.json. No external services; nothing leaves the browser.
(function () {
  var input = document.getElementById('q');
  var list = document.getElementById('search-results');
  var status = document.getElementById('search-status');
  if (!input || !list) return;
  var docs = null, timer = null;

  function esc(s) { return String(s).replace(/[&<>"]/g, function (c) { return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]; }); }
  function terms(q) { return q.toLowerCase().split(/[^a-z0-9_@#.]+/).filter(function (t) { return t.length > 1; }); }
  function count(hay, needle) { var n = 0, i = hay.indexOf(needle); while (i !== -1 && n < 20) { n++; i = hay.indexOf(needle, i + needle.length); } return n; }

  function snippet(d, ts) {
    var body = d.b, low = body.toLowerCase(), at = -1;
    for (var i = 0; i < ts.length && at < 0; i++) at = low.indexOf(ts[i]);
    if (at < 0) return esc(d.d);
    var start = Math.max(0, at - 70), end = Math.min(body.length, at + 150);
    var out = esc((start ? '… ' : '') + body.slice(start, end) + (end < body.length ? ' …' : ''));
    ts.forEach(function (t) {
      out = out.replace(new RegExp('(' + t.replace(/[.*+?^${}()|[\]\\]/g, '\\$&') + ')', 'ig'), '<mark>$1</mark>');
    });
    return out;
  }

  function run() {
    var q = input.value.trim(), ts = terms(q);
    if (!ts.length) { list.innerHTML = ''; status.textContent = q ? 'Type at least two characters.' : ''; return; }
    var hits = [];
    docs.forEach(function (d) {
      var score = 0, all = true;
      ts.forEach(function (t) {
        var s = count(d._t, t) * 12 + count(d._g, t) * 6 + count(d._d, t) * 4 + count(d._q, t) * 4 + count(d._b, t);
        if (!s && t.length > 3 && d._s.indexOf(t) !== -1) s = 8;   // "alwayson" finds "Always On"
        if (!s) all = false;
        score += s;
      });
      if (all) hits.push({ d: d, s: score });
    });
    hits.sort(function (a, b) { return b.s - a.s; });
    status.textContent = hits.length ? hits.length + (hits.length === 1 ? ' result' : ' results') + ' for "' + q + '"' : 'Nothing found for "' + q + '". Try a shorter or different word.';
    list.innerHTML = hits.slice(0, 30).map(function (h) {
      var qa = h.d.q ? '<p class="q"><b>Quick answer:</b> ' + esc(h.d.q) + '</p>' : '';
      return '<li><a href="' + esc(h.d.u) + '">' + esc(h.d.t) + '</a><p>' + esc(h.d.k) + ' · ' + snippet(h.d, ts) + '</p>' + qa + '</li>';
    }).join('');
  }

  var q0 = new URLSearchParams(location.search).get('q');
  if (q0) input.value = q0;
  status.textContent = 'Loading…';
  fetch(window.SEARCH_INDEX).then(function (r) { return r.json(); }).then(function (data) {
    docs = data.map(function (d) {
      d._t = d.t.toLowerCase(); d._d = d.d.toLowerCase(); d._g = d.g.toLowerCase(); d._b = d.b.toLowerCase(); d.q = d.q || ''; d._q = d.q.toLowerCase();
      d._s = (d._t + ' ' + d._g + ' ' + d._d).replace(/[^a-z0-9]+/g, '');
      return d;
    });
    status.textContent = '';
    run();
    input.addEventListener('input', function () { clearTimeout(timer); timer = setTimeout(run, 120); });
  }).catch(function () { status.textContent = 'Search could not load. Please refresh the page.'; });
})();
