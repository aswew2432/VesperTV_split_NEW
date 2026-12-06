/*
 * net.js: reading data from the internet on a TV.
 *
 * A webOS app runs from a file:// page, so every request it makes is
 * cross-origin and the browser only lets it read the answer when the server
 * sends CORS headers. Most IPTV servers do not. Two ways out, tried in this
 * order:
 *
 *   1. direct   — a plain GET. Works when the server allows it.
 *   2. helper   — GET <helper>?url=<the same address>. The helper is a tiny
 *                 program (tools/webos_html/fetch_helper.py) that runs on a
 *                 PC or a server, reads the address and returns the answer
 *                 with CORS headers. It sees the playlist link, so it is
 *                 only used after the viewer agrees (Settings > Fetch helper).
 *
 * Media itself (<video>) is not subject to CORS, so streams always play
 * directly from the provider.
 */
(function (window) {
  'use strict';
  var V = window.V;

  function NetError(kind, status, message) {
    this.kind = kind;          /* blocked | http | timeout | parse | auth | data */
    this.status = status || 0;
    this.message = message || '';
  }
  NetError.prototype = Object.create(Error.prototype);
  NetError.prototype.constructor = NetError;
  NetError.prototype.toString = function () { return this.message; };
  V.NetError = NetError;

  function header(x, name) {
    try { return x.getResponseHeader(name); } catch (e) { return null; }
  }

  var active = [];
  var relayWantsHeader = false;   /* set after the relay answers 403 to a plain GET */

  function xhrGet(url, opts) {
    opts = opts || {};
    return new Promise(function (resolve, reject) {
      var x = new XMLHttpRequest(), done = false, job = { x: x, cancelled: false };
      active.push(job);
      var timer = setTimeout(function () {
        finish(new NetError('timeout', 0, 'The server took too long to answer'));
        try { x.abort(); } catch (e) { /* already gone */ }
      }, opts.timeout || 30000);
      function finish(err, text) {
        if (done) return;
        done = true;
        clearTimeout(timer);
        var at = active.indexOf(job);
        if (at >= 0) active.splice(at, 1);
        if (err) reject(err); else resolve(text);
      }
      function fail() {
        if (job.cancelled) finish(new NetError('cancel', 0, 'Cancelled'));
        else finish(new NetError('blocked', 0, 'No answer (the server refused or is unreachable)'));
      }
      /* No custom request headers on ordinary requests: a header would make
       * the browser send a preflight, which most servers do not answer. The
       * pairing relay is the exception (opts.appHeader). */
      try { x.open('GET', url, true); } catch (e) { finish(new NetError('blocked', 0, 'Bad address')); return; }
      if (opts.appHeader) {
        try { x.setRequestHeader('X-VesperTV-App', '1'); } catch (e) { /* older browsers */ }
      }
      x.onreadystatechange = function () {
        if (x.readyState !== 4) return;
        if (x.status === 0) { fail(); return; }
        var text = x.responseText;
        /* The helper passes the real status of the other server on. */
        var up = header(x, 'X-Fetch-Status');
        if (up && +up >= 400) {
          var upErr = new NetError('http', +up, 'The playlist server answered ' + up);
          upErr.fromUpstream = true;   /* not the helper's own status */
          finish(upErr);
          return;
        }
        if (x.status >= 200 && x.status < 300) finish(null, text);
        else {
          var err = new NetError('http', x.status, 'The server answered ' + x.status);
          err.detail = header(x, 'X-Fetch-Error') || '';
          finish(err);
        }
      };
      x.onerror = fail;
      try { x.send(); } catch (e) { fail(); }
    });
  }

  function viaHelper(url, opts) {
    var helper = V.trim(V.settings.get('helper'));
    if (!helper) return Promise.reject(new NetError('blocked', 0, 'No answer'));
    var h = helper + (helper.indexOf('?') >= 0 ? '&' : '?') + 'url=' + encodeURIComponent(url);
    if (opts.appHeader) h += '&app=1';
    var slow = { timeout: (opts.timeout || 30000) + 20000, appHeader: false };
    return xhrGet(h, slow).then(function (text) {
      V.net.last = { tier: 'helper', url: url, at: Date.now() };
      return text;
    }, function (e) {
      V.net.last = { tier: 'helper', url: url, at: Date.now(), error: e.message };
      /* The helper answers 200 for whatever the other server said, so a
       * status of its own means the helper itself refused or failed. */
      if (!e.fromUpstream && e.kind === 'http') {
        throw new NetError('helper', e.status, 'The fetch helper at ' + helper + ' did not fetch the address (HTTP ' +
          e.status + (e.detail ? ': ' + e.detail : '') + ')');
      }
      if (e.kind === 'blocked' || e.kind === 'timeout') {
        throw new NetError('helper', 0, 'The fetch helper at ' + helper + ' could not be reached.');
      }
      throw e;
    });
  }

  V.net = {
    last: null,
    /* opts: {timeout, appHeader, noHelper}. appHeader is for the pairing
     * relay: it may want X-VesperTV-App, and it asks the helper for the same
     * header (app=1). */
    get: function (url, opts) {
      opts = opts || {};
      var withHeader = !!opts.appHeader && relayWantsHeader;
      function direct(o) {
        return xhrGet(url, o).then(function (text) {
          V.net.last = { tier: 'direct', url: url, at: Date.now() };
          return text;
        }, function (e) {
          V.net.last = { tier: 'direct', url: url, at: Date.now(), error: e.message };
          throw e;
        });
      }
      var plain = opts.appHeader ? { timeout: opts.timeout } : opts;
      var chain = direct(withHeader ? { timeout: opts.timeout, appHeader: true } : plain);
      if (opts.appHeader && !withHeader) {
        /* A header means a preflight, so the plain request goes first; after
         * a 403 the header is used, and remembered for the next polls. */
        chain = chain.catch(function (e) {
          if (e.kind !== 'http' || e.status !== 403) throw e;
          relayWantsHeader = true;
          return direct({ timeout: opts.timeout, appHeader: true });
        });
      }
      if (opts.noHelper || !V.trim(V.settings.get('helper'))) return chain;
      return chain.catch(function (e) {
        /* Only a refusal goes to the helper; an HTTP error is the server's
         * own answer and would be the same through the helper. */
        if (e.kind === 'blocked' || e.kind === 'timeout') return viaHelper(url, opts);
        throw e;
      });
    },
    /* Aborts every request in flight (the Back key during a long download). */
    cancel: function () {
      active.slice(0).forEach(function (job) {
        job.cancelled = true;
        try { job.x.abort(); } catch (e) { /* already gone */ }
      });
    },
    getJson: function (url, opts) {
      return V.net.get(url, opts).then(function (text) {
        try { return JSON.parse(text); } catch (e) {
          throw new NetError('parse', 0, 'The server did not send a readable answer');
        }
      });
    },
    describe: function (e) {
      if (!e) return 'Something went wrong.';
      return e.message || String(e);
    },
    xhrGet: xhrGet
  };

  /* ------------------------------------------------------------ Luna ---- */
  /* webOS services (the TV's own API). PalmServiceBridge is the low-level
   * bridge every webOS TV exposes; webOSTV.js only wraps it. */

  V.lunaAvailable = function () {
    return !!(window.PalmServiceBridge || (window.webOS && window.webOS.service && window.webOS.service.request));
  };
  V.luna = function (service, method, params, onOk, onErr, subscribe) {
    var handle = { cancel: function () {} };
    try {
      if (window.PalmServiceBridge) {
        var b = new PalmServiceBridge();
        b.onservicecallback = function (msg) {
          var r;
          try { r = JSON.parse(msg); } catch (e) { r = { returnValue: false, errorText: String(msg) }; }
          if (r.returnValue === false) { if (onErr) onErr(r); } else if (onOk) onOk(r);
        };
        b.call(service + '/' + method, JSON.stringify(params || {}));
        handle.cancel = function () { try { b.cancel(); } catch (e) { /* done */ } };
        return handle;
      }
      if (window.webOS && window.webOS.service && window.webOS.service.request) {
        var sub = window.webOS.service.request(service, {
          method: method, parameters: params || {}, subscribe: !!subscribe,
          onSuccess: onOk, onFailure: onErr
        });
        handle.cancel = function () { try { sub.cancel(); } catch (e) { /* done */ } };
        return handle;
      }
    } catch (e) {
      if (onErr) onErr({ errorText: String(e) });
      return handle;
    }
    if (onErr) onErr({ errorText: 'This TV has no webOS service bridge' });
    return handle;
  };

  /* --------------------------------------------- local cache (IndexedDB) ---- */
  /* Big downloads (the M3U file, the XMLTV guide) are kept on the TV for a
   * few hours so every app start does not re-download them. Best effort:
   * everything resolves to null when the browser has no IndexedDB. */

  V.idb = (function () {
    var dbp = null;
    function open() {
      if (dbp) return dbp;
      dbp = new Promise(function (resolve) {
        if (!window.indexedDB) { resolve(null); return; }
        var rq;
        try { rq = window.indexedDB.open('vespertv_html', 1); } catch (e) { resolve(null); return; }
        rq.onupgradeneeded = function () {
          try { rq.result.createObjectStore('cache'); } catch (e) { /* exists */ }
        };
        rq.onsuccess = function () { resolve(rq.result); };
        rq.onerror = function () { resolve(null); };
        rq.onblocked = function () { resolve(null); };
      });
      return dbp;
    }
    function run(mode, fn) {
      return open().then(function (db) {
        return new Promise(function (resolve) {
          if (!db) { resolve(null); return; }
          var rq;
          try { rq = fn(db.transaction('cache', mode).objectStore('cache')); } catch (e) { resolve(null); return; }
          rq.onsuccess = function () { resolve(rq.result === undefined ? null : rq.result); };
          rq.onerror = function () { resolve(null); };
        });
      });
    }
    return {
      get: function (key) { return run('readonly', function (s) { return s.get(key); }); },
      set: function (key, value) { return run('readwrite', function (s) { return s.put(value, key); }); },
      del: function (key) { return run('readwrite', function (s) { return s.delete(key); }); },
      clear: function () { return run('readwrite', function (s) { return s.clear(); }); }
    };
  })();
})(window);
