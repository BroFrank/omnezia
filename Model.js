// Access-key parsing and readout formatting for Omnezia.
//
// A key is `vpn://` + base64url of one of three payloads:
//   1. a WireGuard/AmneziaWG INI config, base64'd as-is (third-party exports)
//   2. zlib-compressed Amnezia JSON (`qCompress`: 4-byte length header + zlib)
//   3. a gateway key: `000000ff` + compressed JSON holding an API key
// Only (1) and the AWG/WG container of (2) can be run by amneziawg-go; (3)
// needs the Amnezia API, so it is reported as unsupported rather than guessed.
//
// INI field rules follow amneziawg-tools `src/config.c` and amnezia-client's
// `configKeys.h` / `protocolConstants.h`.

var MAX_KEY_BODY_CHARS = 8192;
var MAX_PAYLOAD_CHARS = 8192;
var MAX_INTERFACE_NAME = 15;
var MAX_NAME_CHARS = 40;

var BASE64_ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

// Keys that make a config AmneziaWG rather than plain WireGuard.
var AWG_KEYS = [
  "Jc", "Jmin", "Jmax", "S1", "S2", "S3", "S4",
  "H1", "H2", "H3", "H4", "I1", "I2", "I3", "I4", "I5",
  "HeaderProtectionKey", "ContentPaddingAddition",
  "RekeyAfterTime", "RekeyTimeout", "RejectAfterTime", "KeepaliveTimeout",
  "MaxHandshakeAttempts", "RandomTrailers", "DisableCookies"
];

// Presence of any of these marks AWG 3.x (3.1 when the bools are on).
var AWG3_KEYS = [
  "HeaderProtectionKey", "ContentPaddingAddition",
  "RekeyAfterTime", "RekeyTimeout", "RejectAfterTime", "KeepaliveTimeout",
  "MaxHandshakeAttempts", "RandomTrailers", "DisableCookies"
];

var UAPI_BOOL_KEYS = ["RandomTrailers", "DisableCookies"];

// `[Interface]` keys amneziawg-go does not accept; only awg-quick consumes them.
var QUICK_ONLY_KEYS = ["Address", "DNS", "MTU", "Table", "PreUp", "PostUp", "PreDown", "PostDown", "SaveConfig"];

function localPath(url) {
  var text = String(url || "");
  if (text.indexOf("file://") === 0) text = text.slice("file://".length);
  var q = text.indexOf("?");
  if (q >= 0) text = text.slice(0, q);
  return text;
}

function stripPrefix(raw) {
  var text = String(raw || "").trim();
  if (text.indexOf("vpn://") === 0) text = text.slice("vpn://".length);
  // Base64 bodies wrap in clipboard copies; whitespace inside is not data.
  text = text.replace(/\s+/g, "");
  if (text.length > MAX_KEY_BODY_CHARS) return "";
  return text;
}

// Decodes base64url (or base64) into a byte string: one char per byte.
function decodeBase64Bytes(body) {
  var chars = [];
  var bits = 0;
  var bitCount = 0;
  for (var i = 0; i < body.length; i++) {
    var ch = body.charAt(i);
    if (ch === "=") break;
    var value = BASE64_ALPHABET.indexOf(ch === "-" ? "+" : ch === "_" ? "/" : ch);
    if (value < 0) return { ok: false, error: "Not a base64 key" };
    bits = (bits << 6) | value;
    bitCount += 6;
    if (bitCount >= 8) {
      bitCount -= 8;
      chars.push((bits >> bitCount) & 0xff);
      // Drop the bytes already emitted; only the leftover bits matter.
      bits &= (1 << bitCount) - 1;
    }
  }
  if (chars.length === 0) return { ok: false, error: "Empty key" };
  var text = "";
  for (var j = 0; j < chars.length; j++) text += String.fromCharCode(chars[j]);
  return { ok: true, bytes: text };
}

// Base64 that must end up as text: config bodies and key material.
function decodeBase64(body) {
  var decoded = decodeBase64Bytes(body);
  if (!decoded.ok) return decoded;
  // Config payloads are ASCII; anything else is binary we cannot read.
  if (/[\x00-\x08\x0e-\x1f\x7f]/.test(decoded.bytes)) return { ok: false, error: "Key is not readable text" };
  return { ok: true, text: decoded.bytes };
}

// Amnezia's JSON keys are Qt's qCompress output: a 4-byte big-endian length,
// then a zlib stream. QML has no inflate, so this is a compact DEFLATE decoder
// — stored, fixed, and dynamic blocks — which is all a key of a few KB needs.
var LENGTH_BASE = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258];
var LENGTH_EXTRA = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0];
var DIST_BASE = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577];
var DIST_EXTRA = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13];
var CODE_LENGTH_ORDER = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15];
var MAX_INFLATED_CHARS = 32768;

// Canonical Huffman, decoded one bit at a time: keys are small, so the cost of
// a table per symbol beats building a lookup per bit length.
function huffmanDecoder(lengths) {
  var maxLen = 0;
  var counts = [];
  for (var i = 0; i < lengths.length; i++) {
    var len = lengths[i];
    if (len > 0) {
      counts[len] = (counts[len] || 0) + 1;
      if (len > maxLen) maxLen = len;
    }
  }
  if (maxLen === 0) return function () { throw new Error("Key holds no Huffman table"); };

  var symbols = [];
  for (var l = 1; l <= maxLen; l++) {
    for (var s = 0; s < lengths.length; s++) if (lengths[s] === l) symbols.push(s);
  }

  var first = [];
  var start = [];
  var code = 0;
  var offset = 0;
  for (var l2 = 1; l2 <= maxLen; l2++) {
    first[l2] = code;
    start[l2] = offset;
    offset += counts[l2] || 0;
    code = (code + (counts[l2] || 0)) << 1;
  }

  return function (readBit) {
    var value = 0;
    for (var len = 1; len <= maxLen; len++) {
      value = (value << 1) | readBit();
      var count = counts[len] || 0;
      if (value >= first[len] && value < first[len] + count) return symbols[start[len] + (value - first[len])];
    }
    throw new Error("Key holds an unknown symbol");
  };
}

// `data` is a byte string (one char per byte), as decodeBase64 produces.
function inflateZlib(data) {
  var pos = 0;
  var currentByte = 0;
  var bitsUsed = 0;

  function readBit() {
    if (bitsUsed === 0) {
      if (pos >= data.length) throw new Error("Key is truncated");
      currentByte = data.charCodeAt(pos++);
    }
    var value = (currentByte >> bitsUsed) & 1;
    bitsUsed = (bitsUsed + 1) % 8;
    return value;
  }

  function readBits(count) {
    var value = 0;
    for (var i = 0; i < count; i++) value |= readBit() << i;
    return value;
  }

  function readAlignedByte() {
    bitsUsed = 0;
    if (pos >= data.length) throw new Error("Key is truncated");
    return data.charCodeAt(pos++);
  }

  var cmf = readAlignedByte();
  var flg = readAlignedByte();
  if ((cmf & 15) !== 8 || ((cmf << 8) | flg) % 31 !== 0) throw new Error("Key is not compressed data");
  // FDICT is bit 5 of FLG (bits 6-7 are the compression level). A preset
  // dictionary would need the dictionary itself, which keys never use.
  if ((flg >> 5) & 1) throw new Error("Key uses a compression dictionary");

  var fixedLiteral = [];
  for (var i = 0; i < 288; i++) {
    fixedLiteral[i] = i < 144 ? 8 : i < 256 ? 9 : i < 280 ? 7 : 8;
  }
  var fixedDistance = [];
  for (var d = 0; d < 30; d++) fixedDistance[d] = 5;

  var out = [];
  while (true) {
    var isFinal = readBit();
    var blockType = readBits(2);

    if (blockType === 0) {
      var storedLen = readAlignedByte() | (readAlignedByte() << 8);
      if (readAlignedByte() !== (~storedLen & 0xff) || readAlignedByte() !== ((~storedLen >> 8) & 0xff)) {
        throw new Error("Key is corrupted");
      }
      for (var i = 0; i < storedLen; i++) out.push(String.fromCharCode(readAlignedByte()));
    } else if (blockType === 1) {
      inflateBlock(huffmanDecoder(fixedLiteral), huffmanDecoder(fixedDistance), readBit, readBits, out);
    } else if (blockType === 2) {
      var litLengths = [];
      var distLengths = [];
      var hlit = readBits(5) + 257;
      var hdist = readBits(5) + 1;
      if (hlit > 286 || hdist > 30) throw new Error("Key holds too many code lengths");
      // The permuted code-length list holds bits(4) + 4 entries, not bits(4) + 19.
      var hclen = readBits(4) + 4;

      var codeLengths = [];
      for (var c = 0; c < 19; c++) codeLengths[c] = 0;
      for (var c2 = 0; c2 < hclen; c2++) codeLengths[CODE_LENGTH_ORDER[c2]] = readBits(3);
      var codeRead = huffmanDecoder(codeLengths);

      var filled = 0;
      while (filled < hlit + hdist) {
        var sym = codeRead(readBit);
        if (sym < 16) {
          if (filled < hlit) litLengths[filled] = sym; else distLengths[filled - hlit] = sym;
          filled++;
        } else {
          var previous = filled < hlit ? litLengths[filled - 1] : distLengths[filled - hlit - 1];
          var repeats;
          var value;
          if (sym === 16) { repeats = 3 + readBits(2); value = previous; }
          else if (sym === 17) { repeats = 3 + readBits(3); value = 0; }
          else { repeats = 11 + readBits(7); value = 0; }
          for (var r = 0; r < repeats; r++) {
            if (filled < hlit) litLengths[filled] = value; else distLengths[filled - hlit] = value;
            filled++;
          }
        }
      }
      inflateBlock(huffmanDecoder(litLengths), huffmanDecoder(distLengths), readBit, readBits, out);
    } else {
      throw new Error("Key is corrupted");
    }

    if (isFinal) break;
  }

  if (out.length > MAX_INFLATED_CHARS) throw new Error("Key decompresses to more than 32 KB");
  return out.join("");
}

function inflateBlock(litDecode, distDecode, readBit, readBits, out) {
  while (true) {
    var symbol = litDecode(readBit);
    if (symbol === 256) return;
    if (symbol < 256) {
      out.push(String.fromCharCode(symbol));
      continue;
    }
    // Length symbols are 257..285; 256 is end-of-block, handled above.
    var lengthIndex = symbol - 257;
    if (lengthIndex >= LENGTH_BASE.length) throw new Error("Key holds an invalid length");
    var copyLength = LENGTH_BASE[lengthIndex] + readBits(LENGTH_EXTRA[lengthIndex]);
    var distanceSymbol = distDecode(readBit);
    if (distanceSymbol >= DIST_BASE.length) throw new Error("Key holds an invalid distance");
    var copyDistance = DIST_BASE[distanceSymbol] + readBits(DIST_EXTRA[distanceSymbol]);
    if (copyDistance > out.length) throw new Error("Key is corrupted");
    // Pin the source before appending: overlapping copies must read the bytes
    // as they were, not the growing buffer.
    var start = out.length - copyDistance;
    for (var i = 0; i < copyLength; i++) out.push(out[start + i]);
    if (out.length > MAX_INFLATED_CHARS) throw new Error("Key decompresses to more than 32 KB");
  }
}

// Figures out which of the three key shapes the caller handed over.
function toConfig(raw) {
  var text = String(raw || "").trim();
  if (text.indexOf("[Interface]") >= 0) return { ok: true, text: text, name: "" };

  var body = stripPrefix(text);
  if (body === "") return { ok: false, error: "Key is empty" };
  // A gateway key shared as plain text rather than base64.
  if (body.indexOf("000000ff") === 0) {
    return { ok: false, error: "Gateway key — needs the Amnezia client to fetch its config" };
  }

  var decoded = decodeBase64Bytes(body);
  if (!decoded.ok) {
    // A JSON key pasted without the prefix is still readable.
    return extractFromAmneziaJson(text);
  }

  var payload = decoded.bytes;
  // Amnezia marks a gateway key with literal ASCII, then appends qCompress data.
  if (payload.indexOf("000000ff") === 0) {
    return { ok: false, error: "Gateway key — needs the Amnezia client to fetch its config" };
  }

  // qCompress writes the uncompressed size as four bytes, then a zlib stream,
  // so the zlib magic sits at offset 4. Keys written by other tools may carry
  // a bare zlib stream, which starts with the magic instead.
  var compressedAt = payload.charCodeAt(4) === 0x78 ? 4 : payload.charCodeAt(0) === 0x78 ? 0 : -1;
  if (compressedAt >= 0) {
    try {
      return extractFromAmneziaJson(inflateZlib(payload.slice(compressedAt)));
    } catch (e) {
      return { ok: false, error: "Key is compressed but unreadable (" + e.message + ")" };
    }
  }

  if (payload.charCodeAt(0) === 0x7b) return extractFromAmneziaJson(payload);
  if (/[\x00-\x08\x0e-\x1f\x7f]/.test(payload)) return { ok: false, error: "Key is not readable text" };
  if (payload.indexOf("[Interface]") >= 0) return { ok: true, text: payload, name: "" };
  return extractFromAmneziaJson(payload);
}

function keyBytes(value) {
  // Key material is binary, so it goes through the byte decoder: decodeBase64
  // rejects control characters, which every real key contains.
  var decoded = decodeBase64Bytes(String(value || "").replace(/\s+/g, ""));
  if (!decoded.ok) return null;
  // The decoder returns one char per byte, so length is the byte count.
  return decoded.bytes.length === 32 ? decoded.bytes : null;
}

function parseRange(value, max, label) {
  var text = String(value || "").trim();
  if (text === "") return { ok: false, error: label + " is empty" };
  var parts = text.split("-");
  if (parts.length > 2) return { ok: false, error: label + " is not a number or range" };
  var lo = Number(parts[0]);
  var hi = parts.length === 2 ? Number(parts[1]) : lo;
  if (!Number.isInteger(lo) || !Number.isInteger(hi)) return { ok: false, error: label + " is not a whole number" };
  if (lo < 0 || hi < 0) return { ok: false, error: label + " is negative" };
  if (hi > max || lo > max) return { ok: false, error: label + " is too large" };
  if (lo > hi) return { ok: false, error: label + " starts above its end" };
  return { ok: true, lo: lo, hi: hi };
}

function parseBool(value, label) {
  var text = String(value || "").trim().toLowerCase();
  if (text === "on" || text === "1" || text === "true" || text === "yes") return { ok: true, value: true };
  if (text === "off" || text === "0" || text === "false" || text === "no") return { ok: true, value: false };
  return { ok: false, error: label + " is not on/off" };
}

// Splits an INI config into its two sections, keeping `I1`..`I5` values
// verbatim: signature tags are whitespace-sensitive, and amneziawg-tools only
// strips spaces on other lines.
function parseIni(text) {
  var lines = String(text || "").split(/\r?\n/);
  if (lines.length === 0 || lines.length > 120) return { ok: false, error: "Config has too many lines" };
  var interfaceSection = null;
  var peerSection = null;
  var section = null;
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i];
    var stripped = line.split("#")[0];
    var trimmed = stripped.trim();
    if (trimmed === "") continue;
    if (trimmed.indexOf("[") === 0) {
      var name = trimmed.toLowerCase();
      if (name === "[interface]") { section = {}; interfaceSection = section; continue; }
      if (name === "[peer]") { section = {}; peerSection = section; continue; }
      return { ok: false, error: "Unknown section " + trimmed };
    }
    if (section === null) return { ok: false, error: "Fields outside a section" };
    var eq = trimmed.indexOf("=");
    if (eq < 0) return { ok: false, error: "Line without a value" };
    var key = trimmed.slice(0, eq).trim();
    var rawValue = trimmed.slice(eq + 1);
    var value = key.indexOf("I") === 0 && key.length === 2 ? rawValue : rawValue.trim();
    section[key.toLowerCase()] = { key: key, value: value };
  }
  if (interfaceSection === null) return { ok: false, error: "No [Interface] section" };
  if (peerSection === null) return { ok: false, error: "No [Peer] section" };
  return { ok: true, interface: interfaceSection, peer: peerSection };
}

function endpointOf(value) {
  var text = String(value || "").trim();
  if (text === "") return { ok: false, error: "Missing Endpoint" };
  var host = text;
  var port = "";
  // IPv6 endpoints are bracketed: [::1]:51820.
  if (text.indexOf("[") === 0) {
    var close = text.indexOf("]");
    if (close < 0) return { ok: false, error: "Endpoint host is malformed" };
    host = text.slice(1, close);
    var rest = text.slice(close + 1);
    if (rest.indexOf(":") === 0) port = rest.slice(1);
  } else if (text.indexOf(":") > 0 && text.indexOf(":") === text.lastIndexOf(":") && text.indexOf(".") > 0) {
    var split = text.split(":");
    host = split[0];
    port = split[1];
  }
  if (host === "") return { ok: false, error: "Endpoint host is empty" };
  if (host.length > 128) return { ok: false, error: "Endpoint host is too long" };
  if (port !== "") {
    var portNumber = Number(port);
    if (!Number.isInteger(portNumber) || portNumber < 1 || portNumber > 65535) return { ok: false, error: "Endpoint port is not valid" };
  }
  return { ok: true, host: host, port: port };
}

function validateIni(parsed) {
  var iface = parsed.interface;
  var peer = parsed.peer;

  if (!iface.privatekey) return { ok: false, error: "Missing PrivateKey" };
  if (keyBytes(iface.privatekey.value) === null) return { ok: false, error: "PrivateKey is not a 32-byte key" };
  if (!peer.publickey) return { ok: false, error: "Missing PublicKey" };
  if (keyBytes(peer.publickey.value) === null) return { ok: false, error: "PublicKey is not a 32-byte key" };

  var endpoint = endpointOf(peer.endpoint ? peer.endpoint.value : "");
  if (!endpoint.ok) return { ok: false, error: endpoint.error };
  if (!peer.allowedips) return { ok: false, error: "Missing AllowedIPs" };
  var allowedIps = String(peer.allowedips.value).split(",").map(function(v) { return v.trim(); }).filter(function(v) { return v !== ""; });
  if (allowedIps.length === 0) return { ok: false, error: "AllowedIPs is empty" };
  for (var i = 0; i < allowedIps.length; i++) {
    if (!/^[0-9a-f:.]+\/(\d{1,3})$/i.test(allowedIps[i])) return { ok: false, error: "AllowedIPs contains a malformed CIDR" };
  }
  if (peer.presharedkey && keyBytes(peer.presharedkey.value) === null) return { ok: false, error: "PresharedKey is not a 32-byte key" };

  if (iface.mtu) {
    var mtu = Number(iface.mtu.value);
    if (!Number.isInteger(mtu) || mtu < 68 || mtu > 1500) return { ok: false, error: "MTU is out of range" };
  }
  if (iface.address) {
    var addresses = String(iface.address.value).split(",").map(function(v) { return v.trim(); }).filter(function(v) { return v !== ""; });
    for (var a = 0; a < addresses.length; a++) {
      if (!/^[0-9a-f:.]+\/(\d{1,3})$/i.test(addresses[a])) return { ok: false, error: "Address contains a malformed CIDR" };
    }
  }

  var isAwg = false;
  var isAwg3 = false;
  for (var k = 0; k < AWG_KEYS.length; k++) {
    var entry = iface[AWG_KEYS[k].toLowerCase()];
    if (!entry || entry.value === "") continue;
    isAwg = true;
    if (AWG3_KEYS.indexOf(AWG_KEYS[k]) >= 0) isAwg3 = true;
    if (UAPI_BOOL_KEYS.indexOf(AWG_KEYS[k]) >= 0) {
      var boolValue = parseBool(entry.value, AWG_KEYS[k]);
      if (!boolValue.ok) return { ok: false, error: boolValue.error };
      if (boolValue.value) isAwg3 = true;
    } else if (AWG_KEYS[k].indexOf("I") === 0) {
      if (!/^<((b [0-9a-fx]+)|(r \d+)|(rd \d+)|(rc \d+)|(t))>(\s*<((b [0-9a-fx]+)|(r \d+)|(rd \d+)|(rc \d+)|(t))>)*$/i.test(entry.value.trim())) {
        return { ok: false, error: AWG_KEYS[k] + " is not a signature tag list" };
      }
    } else if (AWG_KEYS[k] === "HeaderProtectionKey") {
      if (keyBytes(entry.value) === null) return { ok: false, error: "HeaderProtectionKey is not a 32-byte key" };
    } else {
      var max = AWG_KEYS[k].indexOf("H") === 0 ? 4294967295 : 65535;
      var range = parseRange(entry.value, max, AWG_KEYS[k]);
      if (!range.ok) return { ok: false, error: range.error };
    }
  }
  if (iface.jc && iface.jmin && iface.jmax) {
    var jc = Number(iface.jc.value);
    var jmin = Number(iface.jmin.value);
    var jmax = Number(iface.jmax.value);
    if (Number.isInteger(jmin) && Number.isInteger(jmax) && jmin > jmax) return { ok: false, error: "Jmin is above Jmax" };
  }
  if (peer.persistentkeepalive) {
    var keepalive = parseRange(peer.persistentkeepalive.value, 65535, "PersistentKeepalive");
    if (!keepalive.ok) return { ok: false, error: keepalive.error };
  }

  var dns = iface.dns ? String(iface.dns.value).split(",").map(function(v) { return v.trim(); }).filter(function(v) { return v !== ""; }) : [];
  for (var d = 0; d < dns.length; d++) {
    if (!/^[0-9a-f:.]+$|^[a-z0-9._-]+$/i.test(dns[d])) return { ok: false, error: "DNS entry is malformed" };
  }

  return {
    ok: true,
    kind: isAwg ? "awg" : "wg",
    awgVersion: isAwg3 ? "3.1" : isAwg ? "1.5" : "",
    endpoint: endpoint.host + (endpoint.port !== "" ? ":" + endpoint.port : ""),
    host: endpoint.host,
    address: iface.address ? iface.address.value : "",
    dns: dns,
    mtu: iface.mtu ? iface.mtu.value : "",
    publicKey: peer.publickey.value,
    hasQuickOnlyKeys: QUICK_ONLY_KEYS.some(function(key) { return !!iface[key.toLowerCase()]; })
  };
}

// Amnezia's own JSON keys carry the config inside `containers[].awg.lastConfig`.
function extractFromAmneziaJson(text) {
  var payload;
  try { payload = JSON.parse(text); } catch (e) { return { ok: false, error: "Key is not a config we understand" }; }
  if (!payload || typeof payload !== "object" || Array.isArray(payload)) return { ok: false, error: "Key is not a config we understand" };
  if (payload.api_config || payload.auth_data) return { ok: false, error: "Gateway key — needs the Amnezia client to fetch its config" };
  var containers = payload.containers;
  if (!containers || typeof containers !== "object") return { ok: false, error: "Key holds no WireGuard container" };

  var wanted = payload.default_container || "amnezia-awg2";
  var container = containers[wanted] || containers["amnezia-awg2"] || containers["amnezia-awg"] || containers["amnezia-wireguard"];
  if (!container) return { ok: false, error: "Key holds no WireGuard container" };

  var record = container.awg || container.wireguard;
  if (!record) return { ok: false, error: "Key holds no WireGuard container" };

  var last = record;
  if (typeof record.lastConfig === "string") {
    try { last = JSON.parse(record.lastConfig); } catch (e) { last = record; }
  }

  var conf = typeof last.config === "string" ? last.config : "";
  if (conf.indexOf("[Interface]") >= 0 && conf.indexOf("[Peer]") >= 0) {
    return { ok: true, text: conf, name: String(payload.description || payload.name || "").trim() };
  }

  // Older keys ship the fields instead of a rendered config; rebuild it.
  if (!last.client_priv_key || !last.server_pub_key) return { ok: false, error: "Key holds no usable WireGuard config" };
  var lines = ["[Interface]"];
  lines.push("PrivateKey = " + last.client_priv_key);
  if (last.client_ip) lines.push("Address = " + last.client_ip + "/32");
  if (payload.dns1 || payload.dns2) lines.push("DNS = " + [payload.dns1, payload.dns2].filter(Boolean).join(", "));
  if (last.mtu) lines.push("MTU = " + last.mtu);
  var awgOrder = AWG_KEYS;
  for (var i = 0; i < awgOrder.length; i++) {
    var value = last[awgOrder[i]] || container[awgOrder[i]];
    if (value) lines.push(awgOrder[i] + " = " + value);
  }
  lines.push("", "[Peer]");
  lines.push("PublicKey = " + last.server_pub_key);
  if (last.psk_key) lines.push("PresharedKey = " + last.psk_key);
  var host = String(last.host_name || payload.hostName || "").trim();
  var port = last.port || container.port || 0;
  if (host !== "") lines.push("Endpoint = " + host + (port ? ":" + port : ""));
  var allowed = last.allowed_ips;
  if (allowed && allowed.length) lines.push("AllowedIPs = " + allowed.join(", "));
  if (last.persistent_keep_alive) lines.push("PersistentKeepalive = " + last.persistent_keep_alive);
  return { ok: true, text: lines.join("\n") + "\n", name: String(payload.description || payload.name || "").trim() };
}

// Turns whatever the caller pasted into a validated connection.
function validatePayload(text) {
  var payload = String(text || "");
  if (payload.length > MAX_PAYLOAD_CHARS) return { ok: false, error: "Key payload is too large" };
  var candidate = toConfig(payload);
  if (!candidate || !candidate.ok) return { ok: false, error: (candidate && candidate.error) || "Key is not a WireGuard/AmneziaWG config" };
  var parsed = parseIni(candidate.text);
  if (!parsed.ok) return { ok: false, error: parsed.error };
  var validated = validateIni(parsed);
  if (!validated.ok) return { ok: false, error: validated.error };
  validated.confText = candidate.text.trim() + "\n";
  validated.name = candidate.name || "";
  return validated;
}

function slugify(name, fallback) {
  var text = String(name || "").toLowerCase()
    .replace(/[^a-z0-9_.=-]+/g, "-")
    .replace(/-{2,}/g, "-")
    .replace(/^[-.]+|[-.]+$/g, "");
  if (text === "") text = String(fallback || "").toLowerCase().replace(/[^a-z0-9_.=-]+/g, "-");
  if (text === "") text = "omnezia";
  return text.slice(0, MAX_INTERFACE_NAME);
}

// Interface names are file names, so a duplicate would collide with the
// tunnel of another connection; append a counter instead.
function uniqueId(existing, base) {
  var taken = {};
  for (var i = 0; i < existing.length; i++) taken[existing[i]] = true;
  var slug = slugify(base, "omnezia");
  if (!taken[slug]) return slug;
  for (var n = 2; n < 100; n++) {
    var candidate = slug.slice(0, MAX_INTERFACE_NAME - 2) + n;
    if (!taken[candidate]) return candidate;
  }
  return "omnezia-" + Date.now().toString(36).slice(-4);
}

function displayName(rawName, endpointHost, index) {
  var name = String(rawName || "").trim();
  if (name.length > MAX_NAME_CHARS) name = name.slice(0, MAX_NAME_CHARS);
  if (name !== "") return name;
  if (endpointHost !== "") return endpointHost;
  return "Server " + (index + 1);
}

function formatBytes(bytes) {
  var value = Number(bytes);
  if (!Number.isFinite(value) || value < 0) return "—";
  if (value < 1024) return Math.round(value) + " B";
  var units = ["KiB", "MiB", "GiB", "TiB"];
  var scaled = value / 1024;
  var unit = 0;
  while (scaled >= 1024 && unit < units.length - 1) { scaled /= 1024; unit += 1; }
  return (scaled >= 10 ? Math.round(scaled) : Math.round(scaled * 10) / 10).toString() + " " + units[unit];
}

function formatSpeed(bytesPerSecond) {
  var value = Number(bytesPerSecond);
  if (!Number.isFinite(value) || value <= 0) return "—";
  return formatBytes(value) + "/s";
}

function formatPing(ms) {
  var value = Number(ms);
  if (!Number.isFinite(value) || value < 0) return "—";
  return Math.round(value) + " ms";
}

function parsePingOutput(text) {
  var match = /time=[<]?\s*(\d+(?:\.\d+)?)/.exec(String(text || ""));
  if (!match) return -1;
  var value = Number(match[1]);
  return Number.isFinite(value) ? value : -1;
}

function parseStatistics(text) {
  var value = Number(String(text || "").trim());
  return Number.isFinite(value) && value >= 0 ? value : -1;
}

function linkIsUp(text) {
  var flags = parseInt(String(text || "").trim(), 16);
  if (!Number.isFinite(flags)) return false;
  return (flags & 0x1) !== 0;
}

// `ip -o link show` gives one line per interface:
//   5: omnezia0: <POINTOPOINT,MULTICAST,NOARP,UP,LOWER_UP> mtu 1397 ...
// Reading this instead of /sys lets one poll answer "is the tunnel there"
// for every connection at once, without root.
function parseLinks(raw) {
  var links = {};
  var lines = String(raw || "").split(/\r?\n/);
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i].trim();
    if (line === "") continue;
    var nameMatch = /^\d+:\s*([^:]+):\s/.exec(line);
    if (!nameMatch) continue;
    var name = nameMatch[1].split("@")[0];
    var flagsMatch = /<([^]>*)>/.exec(line);
    var flags = flagsMatch ? flagsMatch[1].split(",") : [];
    var mtuMatch = /\smtu\s+(\d+)/.exec(line);
    links[name] = {
      name: name,
      up: flags.indexOf("UP") >= 0,
      mtu: mtuMatch ? Number(mtuMatch[1]) : -1
    };
  }
  return links;
}

// `cat .../statistics/rx_bytes .../statistics/tx_bytes` prints two numbers.
function parseTransfer(raw) {
  var numbers = String(raw || "").split(/\s+/).filter(function(v) { return v !== ""; });
  var rx = Number(numbers[0]);
  var tx = Number(numbers[1]);
  if (!Number.isFinite(rx) || rx < 0) rx = -1;
  if (!Number.isFinite(tx) || tx < 0) tx = -1;
  return { rx: rx, tx: tx };
}

// The stored connection list. Only display data lives here; the key itself
// stays in conf/<id>.conf, which the root helper reads.
function parseConnections(raw) {
  var payload;
  try { payload = JSON.parse(raw || "[]"); } catch (e) { return []; }
  if (!payload || !Array.isArray(payload)) return [];
  var result = [];
  for (var i = 0; i < payload.length; i++) {
    var entry = payload[i];
    if (!entry || typeof entry !== "object") continue;
    var id = String(entry.id || "");
    if (!/^[A-Za-z0-9_.=-]{1,15}$/.test(id)) continue;
    result.push({
      id: id,
      name: String(entry.name || id),
      endpoint: String(entry.endpoint || ""),
      address: String(entry.address || ""),
      dns: String(entry.dns || ""),
      mtu: String(entry.mtu || ""),
      kind: entry.kind === "wg" ? "wg" : "awg",
      awgVersion: String(entry.awgVersion || ""),
      primary: entry.primary === true
    });
  }
  return result;
}

function serializeConnections(list) {
  var entries = [];
  for (var i = 0; i < list.length; i++) {
    var c = list[i];
    entries.push({
      id: c.id,
      name: c.name,
      endpoint: c.endpoint,
      address: c.address,
      dns: c.dns,
      mtu: c.mtu,
      kind: c.kind,
      awgVersion: c.awgVersion,
      primary: c.primary === true
    });
  }
  return JSON.stringify(entries, null, 2) + "\n";
}

if (typeof module !== "undefined") {
  module.exports = {
    validatePayload: validatePayload,
    toConfig: toConfig,
    inflateZlib: inflateZlib,
    slugify: slugify,
    uniqueId: uniqueId,
    displayName: displayName,
    formatBytes: formatBytes,
    formatSpeed: formatSpeed,
    parsePingOutput: parsePingOutput,
    parseStatistics: parseStatistics,
    linkIsUp: linkIsUp,
    parseLinks: parseLinks,
    parseTransfer: parseTransfer,
    parseConnections: parseConnections,
    serializeConnections: serializeConnections
  };
}
