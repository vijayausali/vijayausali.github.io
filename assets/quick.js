/* Reading aids: folding steps, an "On this page" list, copy buttons, and opening folded sections for links.
   Everything here is an enhancement. Without JavaScript every section stays open and readable. */
(function () {
  var main = document.querySelector('main');
  if (!main) return;
  var chev = '<svg class="chev" width="18" height="18" viewBox="0 0 24 24" aria-hidden="true"><path d="M9 6l6 6-6 6" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"/></svg>';

  /* 1. Fold numbered steps ("## 1. ...") in a post into one line each. Only when there are three or more. */
  var article = document.querySelector('.page > article');
  if (article) {
    /* Only the first unbroken run of numbered h2s, so no section ever moves out of order. */
    var steps = [];
    [].some.call(article.children, function (el) {
      if (el.tagName !== 'H2') return false;
      if (/^\s*\d+\.\s/.test(el.textContent)) { steps.push(el); return false; }
      return steps.length > 0;
    });
    if (steps.length >= 3) {
      var group = document.createElement('div');
      group.className = 'steps';
      group.id = 'steps';
      var head = document.createElement('div');
      head.className = 'steps-h';
      head.innerHTML = '<p class="steps-t">Step by step</p><button class="xall" type="button" aria-controls="steps">Expand all</button>';
      steps[0].parentNode.insertBefore(head, steps[0]);
      steps[0].parentNode.insertBefore(group, steps[0]);
      steps.forEach(function (h, i) {
        var d = document.createElement('details');
        d.className = 'step';
        if (i === 0) d.open = true;
        var s = document.createElement('summary');
        var body = document.createElement('div');
        body.className = 'sb';
        var next = h.nextElementSibling;
        while (next && next.tagName !== 'H2' && !(next.tagName === 'P' && /^\s*References/.test(next.textContent))) {
          var move = next;
          next = next.nextElementSibling;
          body.appendChild(move);
        }
        s.appendChild(h);
        s.insertAdjacentHTML('beforeend', chev);
        d.appendChild(s);
        d.appendChild(body);
        group.appendChild(d);
      });
      var btn = head.querySelector('.xall');
      var all = group.querySelectorAll('details.step');
      var sync = function () {
        var open = [].every.call(all, function (d) { return d.open; });
        btn.textContent = open ? 'Collapse all' : 'Expand all';
      };
      btn.addEventListener('click', function () {
        var open = ![].every.call(all, function (d) { return d.open; });
        [].forEach.call(all, function (d) { d.open = open; });
        sync();
      });
      [].forEach.call(all, function (d) { d.addEventListener('toggle', sync); });
    }

    /* 2. "On this page": every h2 with an id, when there are three or more. */
    var hs = article.querySelectorAll('h2[id]');
    if (hs.length >= 3 && !article.parentNode.classList.contains('no-toc')) {
      var items = [].map.call(hs, function (h) {
        var id = h.id === 'quick-answer-h' ? 'quick-answer' : h.id;
        var a = document.createElement('a');
        a.href = '#' + id;
        var t = h.textContent.trim();
        var m = t.match(/^(\d+\.)\s+(.*)$/);
        if (m) {
          var n = document.createElement('span');
          n.className = 'n';
          n.textContent = m[1];
          a.appendChild(n);
          a.appendChild(document.createTextNode(m[2]));
        } else {
          a.textContent = t;
        }
        var li = document.createElement('li');
        li.appendChild(a);
        return li;
      });
      document.querySelectorAll('.toc-l').forEach(function (ol) {
        items.forEach(function (li) { ol.appendChild(li.cloneNode(true)); });
        var box = ol.closest('.toc-m, .rail');
        if (box) box.hidden = false;
      });
      document.querySelector('.page').classList.add('has-rail');
    }
  }

  /* 3. Copy buttons on every code block. */
  main.querySelectorAll('pre').forEach(function (p) {
    var code = p.querySelector('code') || p;
    var b = document.createElement('button');
    b.type = 'button';
    b.className = 'cp';
    b.textContent = 'Copy';
    b.setAttribute('aria-label', 'Copy code');
    b.addEventListener('click', function () {
      var done = function (t) { b.textContent = t; setTimeout(function () { b.textContent = 'Copy'; }, 1600); };
      if (navigator.clipboard && navigator.clipboard.writeText) {
        navigator.clipboard.writeText(code.innerText).then(function () { done('Copied'); }, function () { done('Select and copy'); });
      } else { done('Select and copy'); }
    });
    /* The button sits in a wrapper, not in the pre, so it stays put when long lines scroll sideways. */
    var w = document.createElement('div');
    w.className = 'cpw';
    p.parentNode.insertBefore(w, p);
    w.appendChild(p);
    w.appendChild(b);
    p.classList.add('has-cp');
  });

  /* 4. Open any folded section that holds a link's target, so links and shared addresses keep working. */
  function reveal(id) {
    if (!id) return;
    var t;
    try { t = document.getElementById(decodeURIComponent(id)); } catch (e) { t = document.getElementById(id); }
    if (!t) return;
    for (var el = t; el; el = el.parentElement) {
      if (el.tagName === 'DETAILS') el.open = true;
    }
    return t;
  }
  document.addEventListener('click', function (e) {
    var a = e.target.closest && e.target.closest('a[href^="#"]');
    if (!a) return;
    /* Opening happens before the browser follows the link, so its normal jump still works. */
    reveal(a.getAttribute('href').slice(1));
    if (a.closest('.toc-m')) a.closest('.toc-m').open = false;
  });
  window.addEventListener('hashchange', function () { var t = reveal(location.hash.slice(1)); if (t) t.scrollIntoView(); });
  if (location.hash) {
    var t0 = reveal(location.hash.slice(1));
    if (t0) setTimeout(function () { t0.scrollIntoView(); }, 0);
  }
})();
