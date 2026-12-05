/*
 * crypto.js: what the phone pairing needs on the TV side.
 *
 * The phone's page (assets/pair/pair.html, served by the pairing relay)
 * encrypts the playlist form with AES-256-GCM in the browser and uploads
 * only ciphertext; the key never leaves the QR code's URL fragment. The TV
 * has to open that blob. This is a small pure-JS AES-GCM (decrypt only), so
 * it does not depend on WebCrypto being available to a file:// page on an
 * old TV. Tested against Node's OpenSSL in tools/webos_html/smoke_test.js.
 */
(function (window) {
  'use strict';
  var V = window.V;

  /* ---------------------------------------------------------- base64 ---- */

  function b64ToBytes(s) {
    s = String(s).replace(/-/g, '+').replace(/_/g, '/');
    while (s.length % 4) s += '=';
    var bin = window.atob(s), out = new Uint8Array(bin.length);
    for (var i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
    return out;
  }
  function bytesToB64(bytes) {
    var bin = '', chunk = 0x8000;
    for (var i = 0; i < bytes.length; i += chunk) {
      bin += String.fromCharCode.apply(null, bytes.subarray(i, Math.min(bytes.length, i + chunk)));
    }
    return window.btoa(bin);
  }
  function bytesToB64url(bytes) {
    return bytesToB64(bytes).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
  }
  function random(n) {
    var out = new Uint8Array(n);
    if (window.crypto && window.crypto.getRandomValues) {
      window.crypto.getRandomValues(out);
      return out;
    }
    for (var i = 0; i < n; i++) out[i] = Math.floor(Math.random() * 256);
    return out;
  }
  function utf8Decode(bytes) {
    var s = '', i = 0, n = bytes.length;
    while (i < n) {
      var c = bytes[i++];
      if (c < 0x80) s += String.fromCharCode(c);
      else if (c < 0xe0) s += String.fromCharCode(((c & 0x1f) << 6) | (bytes[i++] & 0x3f));
      else if (c < 0xf0) s += String.fromCharCode(((c & 0x0f) << 12) | ((bytes[i++] & 0x3f) << 6) | (bytes[i++] & 0x3f));
      else {
        var cp = (((c & 0x07) << 18) | ((bytes[i++] & 0x3f) << 12) | ((bytes[i++] & 0x3f) << 6) | (bytes[i++] & 0x3f)) - 0x10000;
        s += String.fromCharCode(0xd800 + (cp >> 10), 0xdc00 + (cp & 0x3ff));
      }
    }
    return s;
  }

  /* -------------------------------------------------------------- AES ---- */

  var SBOX = null, INV = null;

  function xtime(a) { return ((a << 1) ^ ((a & 0x80) ? 0x1b : 0)) & 0xff; }
  function mul(a, b) {
    var p = 0;
    while (b) {
      if (b & 1) p ^= a;
      a = xtime(a);
      b >>= 1;
    }
    return p;
  }
  function buildTables() {
    SBOX = new Array(256);
    INV = new Array(256);
    var p = 1, q = 1;
    do {
      p = (p ^ xtime(p)) & 0xff;                       /* p *= 3 */
      q ^= (q << 1) & 0xff;                            /* q /= 3 */
      q ^= (q << 2) & 0xff;
      q ^= (q << 4) & 0xff;
      if (q & 0x80) q ^= 0x09;
      q &= 0xff;
      var x = (q ^ ((q << 1) | (q >> 7)) ^ ((q << 2) | (q >> 6)) ^ ((q << 3) | (q >> 5)) ^ ((q << 4) | (q >> 4))) & 0xff;
      SBOX[p] = x ^ 0x63;
    } while (p !== 1);
    SBOX[0] = 0x63;
    for (var i = 0; i < 256; i++) INV[SBOX[i]] = i;
  }

  function expandKey(key) {
    var nk = key.length >> 2, nr = nk + 6, w = new Array(4 * (nr + 1)), i, rcon = 1;
    for (i = 0; i < nk; i++) w[i] = [key[4 * i], key[4 * i + 1], key[4 * i + 2], key[4 * i + 3]];
    for (i = nk; i < 4 * (nr + 1); i++) {
      var t = w[i - 1].slice(0);
      if (i % nk === 0) {
        t = [SBOX[t[1]] ^ rcon, SBOX[t[2]], SBOX[t[3]], SBOX[t[0]]];
        rcon = xtime(rcon);
      } else if (nk > 6 && i % nk === 4) {
        t = [SBOX[t[0]], SBOX[t[1]], SBOX[t[2]], SBOX[t[3]]];
      }
      var p = w[i - nk];
      w[i] = [p[0] ^ t[0], p[1] ^ t[1], p[2] ^ t[2], p[3] ^ t[3]];
    }
    return { w: w, nr: nr };
  }
  function addRoundKey(s, w, round) {
    for (var c = 0; c < 4; c++) {
      var k = w[round * 4 + c];
      s[4 * c] ^= k[0]; s[4 * c + 1] ^= k[1]; s[4 * c + 2] ^= k[2]; s[4 * c + 3] ^= k[3];
    }
  }
  function subBytes(s) { for (var i = 0; i < 16; i++) s[i] = SBOX[s[i]]; }
  function invSubBytes(s) { for (var i = 0; i < 16; i++) s[i] = INV[s[i]]; }
  function shiftRows(s) {
    var t;
    t = s[1]; s[1] = s[5]; s[5] = s[9]; s[9] = s[13]; s[13] = t;
    t = s[2]; s[2] = s[10]; s[10] = t; t = s[6]; s[6] = s[14]; s[14] = t;
    t = s[15]; s[15] = s[11]; s[11] = s[7]; s[7] = s[3]; s[3] = t;
  }
  function invShiftRows(s) {
    var t;
    t = s[13]; s[13] = s[9]; s[9] = s[5]; s[5] = s[1]; s[1] = t;
    t = s[2]; s[2] = s[10]; s[10] = t; t = s[6]; s[6] = s[14]; s[14] = t;
    t = s[3]; s[3] = s[7]; s[7] = s[11]; s[11] = s[15]; s[15] = t;
  }
  function mixColumns(s) {
    for (var c = 0; c < 4; c++) {
      var a0 = s[4 * c], a1 = s[4 * c + 1], a2 = s[4 * c + 2], a3 = s[4 * c + 3];
      s[4 * c] = xtime(a0) ^ (xtime(a1) ^ a1) ^ a2 ^ a3;
      s[4 * c + 1] = a0 ^ xtime(a1) ^ (xtime(a2) ^ a2) ^ a3;
      s[4 * c + 2] = a0 ^ a1 ^ xtime(a2) ^ (xtime(a3) ^ a3);
      s[4 * c + 3] = (xtime(a0) ^ a0) ^ a1 ^ a2 ^ xtime(a3);
    }
  }
  function invMixColumns(s) {
    for (var c = 0; c < 4; c++) {
      var a0 = s[4 * c], a1 = s[4 * c + 1], a2 = s[4 * c + 2], a3 = s[4 * c + 3];
      s[4 * c] = mul(a0, 14) ^ mul(a1, 11) ^ mul(a2, 13) ^ mul(a3, 9);
      s[4 * c + 1] = mul(a0, 9) ^ mul(a1, 14) ^ mul(a2, 11) ^ mul(a3, 13);
      s[4 * c + 2] = mul(a0, 13) ^ mul(a1, 9) ^ mul(a2, 14) ^ mul(a3, 11);
      s[4 * c + 3] = mul(a0, 11) ^ mul(a1, 13) ^ mul(a2, 9) ^ mul(a3, 14);
    }
  }
  function encryptBlock(input, ks) {
    var s = Array.prototype.slice.call(input);
    addRoundKey(s, ks.w, 0);
    for (var r = 1; r < ks.nr; r++) { subBytes(s); shiftRows(s); mixColumns(s); addRoundKey(s, ks.w, r); }
    subBytes(s); shiftRows(s); addRoundKey(s, ks.w, ks.nr);
    return s;
  }
  function decryptBlock(input, ks) {
    var s = Array.prototype.slice.call(input);
    addRoundKey(s, ks.w, ks.nr);
    for (var r = ks.nr - 1; r >= 1; r--) { invShiftRows(s); invSubBytes(s); addRoundKey(s, ks.w, r); invMixColumns(s); }
    invShiftRows(s); invSubBytes(s); addRoundKey(s, ks.w, 0);
    return s;
  }

  /* -------------------------------------------------------------- GCM ---- */

  function gfMul(x, y) {
    var z = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0], v = y.slice(0), i, j;
    for (i = 0; i < 128; i++) {
      if ((x[i >> 3] >> (7 - (i & 7))) & 1) { for (j = 0; j < 16; j++) z[j] ^= v[j]; }
      var lsb = v[15] & 1;
      for (j = 15; j > 0; j--) v[j] = (v[j] >> 1) | ((v[j - 1] & 1) << 7);
      v[0] = v[0] >> 1;
      if (lsb) v[0] ^= 0xe1;
    }
    return z;
  }
  function ghash(h, data) {
    var y = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0], i, j;
    for (i = 0; i + 16 <= data.length; i += 16) {
      for (j = 0; j < 16; j++) y[j] ^= data[i + j];
      y = gfMul(y, h);
    }
    return y;
  }
  function inc32(ctr) {
    for (var i = 15; i >= 12; i--) {
      ctr[i] = (ctr[i] + 1) & 0xff;
      if (ctr[i]) break;
    }
  }
  var ZERO16 = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0];

  /* key: 32 bytes, iv: 12 bytes, ct: ciphertext with the 16-byte tag at the
   * end (what WebCrypto produces). Returns the plaintext or null. */
  function aesGcmDecrypt(key, iv, ct) {
    if (!key || key.length !== 32 || !iv || iv.length !== 12 || !ct || ct.length < 16) return null;
    if (!SBOX) buildTables();
    var ks = expandKey(key), h = encryptBlock(ZERO16, ks);
    var n = ct.length - 16, c = ct.subarray(0, n), tag = ct.subarray(n);
    var out = new Uint8Array(n), j0 = Array.prototype.slice.call(iv), i, off;
    j0.push(0, 0, 0, 1);
    var ctr = j0.slice(0);
    for (off = 0; off < n; off += 16) {
      inc32(ctr);
      var kb = encryptBlock(ctr, ks), m = Math.min(16, n - off);
      for (i = 0; i < m; i++) out[off + i] = c[off + i] ^ kb[i];
    }
    var padLen = (16 - (n % 16)) % 16;
    var g = new Uint8Array(n + padLen + 16);
    g.set(c, 0);
    var bits = n * 8, hi = Math.floor(bits / 4294967296), lo = bits >>> 0, at = n + padLen + 8;
    g[at] = (hi >>> 24) & 0xff; g[at + 1] = (hi >>> 16) & 0xff; g[at + 2] = (hi >>> 8) & 0xff; g[at + 3] = hi & 0xff;
    g[at + 4] = (lo >>> 24) & 0xff; g[at + 5] = (lo >>> 16) & 0xff; g[at + 6] = (lo >>> 8) & 0xff; g[at + 7] = lo & 0xff;
    var y = ghash(h, g), s = encryptBlock(j0, ks), ok = true;
    for (i = 0; i < 16; i++) if ((y[i] ^ s[i]) !== tag[i]) ok = false;
    return ok ? out : null;
  }

  /* ------------------------------------------------------- pair blob ---- */

  V.crypto = {
    b64ToBytes: b64ToBytes,
    bytesToB64: bytesToB64,
    bytesToB64url: bytesToB64url,
    random: random,
    utf8Decode: utf8Decode,
    aesGcmDecrypt: aesGcmDecrypt,
    /* The relay's answer {"iv","ct"} for this key; null when it does not open. */
    openRelay: function (text, keyB64url) {
      try {
        var blob = JSON.parse(text);
        var clear = aesGcmDecrypt(b64ToBytes(keyB64url), b64ToBytes(blob.iv), b64ToBytes(blob.ct));
        if (!clear) return null;
        var data = JSON.parse(utf8Decode(clear));
        if (!data || (data.mode !== 'xtream' && data.mode !== 'm3u')) return null;
        return data;
      } catch (e) { return null; }
    },
    _test: {
      tables: function () { if (!SBOX) buildTables(); return { sbox: SBOX, inv: INV }; },
      encryptBlock: function (key, block) { if (!SBOX) buildTables(); return encryptBlock(block, expandKey(key)); },
      decryptBlock: function (key, block) { if (!SBOX) buildTables(); return decryptBlock(block, expandKey(key)); }
    }
  };
})(window);
