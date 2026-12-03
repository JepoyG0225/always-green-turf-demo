(function () {
  'use strict';
  var key = 'agt-attribution-v1', ttl = 30 * 86400000;
  var fields = ['utm_source', 'utm_medium', 'utm_campaign', 'utm_content', 'utm_term', 'oppref', 'sl', 'htrafficsource', 'gclid', 'gc_id', 'h_ad_id', 'fbclid', 'fbc_id'];
  var current = null;
  try {
    current = JSON.parse(localStorage.getItem(key));
    if (!current || !Number.isFinite(current.savedAt) || Date.now() - current.savedAt > ttl) current = null;
  } catch (_) { current = null; }
  var params = new URLSearchParams(location.search);
  // A new tagged visit replaces the previous channel; direct navigation preserves it.
  if (!current || fields.some(function (name) { return params.has(name); })) {
    current = { savedAt: Date.now() };
    current.landing_url = location.href || '';
    current.referrer = typeof document !== 'undefined' ? document.referrer : '';
    fields.forEach(function (name) {
      var value = params.get(name);
      if (value && value.length <= 256 && !/[<>\x00-\x1f]/.test(value)) current[name] = value;
    });
    try { localStorage.setItem(key, JSON.stringify(current)); } catch (_) {}
  }
  window.agtLeadAttribution = function () { return current ? Object.assign({}, current, { page_url: location.href || '' }) : {}; };
})();
