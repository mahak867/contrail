// src/crypto.ts
var enc = new TextEncoder();
function toHex(bytes) {
  const b = bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes);
  let s = "";
  for (const x of b) s += x.toString(16).padStart(2, "0");
  return s;
}
function fromHex(hex) {
  if (!/^(?:[0-9a-f]{2})*$/i.test(hex)) return null;
  const out = new Uint8Array(hex.length / 2);
  for (let i = 0; i < out.length; i++) out[i] = parseInt(hex.slice(i * 2, i * 2 + 2), 16);
  return out;
}
function toBase64(bytes) {
  let s = "";
  for (const x of bytes) s += String.fromCharCode(x);
  return btoa(s);
}
function fromBase64(b64) {
  if (!/^[A-Za-z0-9+/]*={0,2}$/.test(b64) || b64.length % 4 !== 0) return null;
  try {
    const s = atob(b64);
    const out = new Uint8Array(s.length);
    for (let i = 0; i < s.length; i++) out[i] = s.charCodeAt(i);
    return out;
  } catch {
    return null;
  }
}
async function sha256(bytes) {
  return new Uint8Array(await crypto.subtle.digest("SHA-256", bytes));
}
async function sha256Hex(text) {
  return toHex(await sha256(enc.encode(text)));
}
async function idForToken(tokenHex) {
  if (!/^[0-9a-f]{64}$/.test(tokenHex)) return null;
  return toHex(await sha256(fromHex(tokenHex)));
}
async function hkdf(ikm, salt, info, bytes = 32) {
  const key = await crypto.subtle.importKey("raw", ikm, "HKDF", false, ["deriveBits"]);
  return new Uint8Array(await crypto.subtle.deriveBits({ name: "HKDF", hash: "SHA-256", salt, info: enc.encode(info) }, key, bytes * 8));
}
async function aesKey(raw, usages) {
  return crypto.subtle.importKey("raw", raw, "AES-GCM", false, usages);
}
async function aesSeal(keyBytes, plain, aad, nonce) {
  const key = await aesKey(keyBytes, ["encrypt"]);
  const iv = nonce ?? crypto.getRandomValues(new Uint8Array(12));
  const params = aad ? { name: "AES-GCM", iv, additionalData: aad } : { name: "AES-GCM", iv };
  const ct = new Uint8Array(await crypto.subtle.encrypt(params, key, plain));
  const out = new Uint8Array(12 + ct.length);
  out.set(iv, 0);
  out.set(ct, 12);
  return out;
}
async function aesOpen(keyBytes, combined, aad) {
  if (combined.length < 28) return null;
  const key = await aesKey(keyBytes, ["decrypt"]);
  const iv = combined.slice(0, 12);
  const params = aad ? { name: "AES-GCM", iv, additionalData: aad } : { name: "AES-GCM", iv };
  try {
    return new Uint8Array(await crypto.subtle.decrypt(params, key, combined.slice(12)));
  } catch {
    return null;
  }
}
var INBOX_INFO = "contrail-inbox-v1";
var X25519_PKCS8_PREFIX = fromHex("302e020100300506032b656e04220420");
async function importX25519Private(raw) {
  const der = new Uint8Array(X25519_PKCS8_PREFIX.length + 32);
  der.set(X25519_PKCS8_PREFIX, 0);
  der.set(raw, X25519_PKCS8_PREFIX.length);
  return crypto.subtle.importKey("pkcs8", der, { name: "X25519" }, true, ["deriveBits"]);
}
async function x25519PublicRaw(priv) {
  const jwk = await crypto.subtle.exportKey("jwk", priv);
  return fromBase64(jwk.x.replace(/-/g, "+").replace(/_/g, "/").padEnd(44, "="));
}
async function inboxKey(shared, epk, devicePub) {
  const salt = new Uint8Array(64);
  salt.set(epk, 0);
  salt.set(devicePub, 32);
  return hkdf(shared, salt, INBOX_INFO);
}
async function sealToDevice(devicePub, plain, ephemeral, iv) {
  if (devicePub.length !== 32) throw new Error("bad public key");
  let priv;
  if (ephemeral) {
    priv = await importX25519Private(ephemeral);
  } else {
    const pair = await crypto.subtle.generateKey({ name: "X25519" }, true, ["deriveBits"]);
    priv = pair.privateKey;
  }
  const epk = await x25519PublicRaw(priv);
  const pub = await crypto.subtle.importKey("raw", devicePub, { name: "X25519" }, false, []);
  const shared = new Uint8Array(await crypto.subtle.deriveBits({ name: "X25519", public: pub }, priv, 256));
  const key = await inboxKey(shared, epk, devicePub);
  const ct = await aesSeal(key, plain, void 0, iv);
  return { v: 1, epk: toBase64(epk), ct: toBase64(ct) };
}
async function wrapSecret(secret, plain, owner) {
  const key = await hkdf(enc.encode(secret), enc.encode("contrail-wrap-v1"), "provider-key");
  return toBase64(await aesSeal(key, enc.encode(plain), enc.encode(owner)));
}
async function unwrapSecret(secret, wrapped, owner) {
  const key = await hkdf(enc.encode(secret), enc.encode("contrail-wrap-v1"), "provider-key");
  const bytes = fromBase64(wrapped);
  if (!bytes) return null;
  const plain = await aesOpen(key, bytes, enc.encode(owner));
  return plain ? new TextDecoder().decode(plain) : null;
}

// src/http.ts
var HttpError = class extends Error {
  /** For 429: seconds until the limit's window ends, sent as Retry-After. */
  constructor(status, code, retryAfter2) {
    super(code);
    this.status = status;
    this.code = code;
    this.retryAfter = retryAfter2;
  }
};
var BASE_HEADERS = {
  "content-type": "application/json; charset=utf-8",
  "cache-control": "no-store",
  "x-content-type-options": "nosniff",
  "referrer-policy": "no-referrer"
};
function json(body, status = 200, extra = {}) {
  return new Response(JSON.stringify(body), { status, headers: { ...BASE_HEADERS, ...extra } });
}
function errorResponse(e) {
  const extra = e.status === 429 ? { "retry-after": String(Math.max(1, Math.ceil(e.retryAfter ?? 60))) } : {};
  return json({ error: e.code }, e.status, extra);
}
function checkCors(req, allowSameOrigin = false) {
  if (req.method === "OPTIONS") throw new HttpError(405, "method_not_allowed");
  const origin = req.headers.get("origin");
  if (origin === null) return;
  if (allowSameOrigin && origin === new URL(req.url).origin) return;
  throw new HttpError(403, "browser_requests_not_allowed");
}
async function readBody(req, limit) {
  const declared = Number(req.headers.get("content-length") ?? "0");
  if (declared > limit) throw new HttpError(413, "too_large");
  if (!req.body) return new Uint8Array();
  const reader = req.body.getReader();
  const chunks = [];
  let total = 0;
  for (; ; ) {
    const { done, value } = await reader.read();
    if (done) break;
    total += value.byteLength;
    if (total > limit) {
      await reader.cancel();
      throw new HttpError(413, "too_large");
    }
    chunks.push(value);
  }
  const out = new Uint8Array(total);
  let off = 0;
  for (const c of chunks) {
    out.set(c, off);
    off += c.byteLength;
  }
  return out;
}
async function readJSON(req, limit) {
  const type = req.headers.get("content-type") ?? "";
  if (!type.toLowerCase().startsWith("application/json")) throw new HttpError(415, "json_only");
  const bytes = await readBody(req, limit);
  try {
    const v = JSON.parse(new TextDecoder("utf-8", { fatal: true, ignoreBOM: false }).decode(bytes));
    if (typeof v !== "object" || v === null || Array.isArray(v)) throw new Error();
    return v;
  } catch {
    throw new HttpError(400, "bad_json");
  }
}
async function authId(req) {
  const h = req.headers.get("authorization") ?? "";
  const m = /^Bearer ([0-9a-f]{64})$/.exec(h);
  const id = m ? await idForToken(m[1]) : null;
  if (!id) throw new HttpError(401, "unauthorized");
  return id;
}
function clientIP(req) {
  return req.headers.get("cf-connecting-ip") ?? "unknown";
}

// src/ratelimit.ts
function windowStart(now, windowSeconds) {
  return Math.floor(now / windowSeconds) * windowSeconds;
}
function retryAfter(now, windowSeconds) {
  return Math.max(1, windowStart(now, windowSeconds) + windowSeconds - now);
}
async function allow(db, bucket, limit, windowSeconds, now) {
  return await count(db, now, [[bucket, limit, windowSeconds]]) === 0;
}
async function check(db, bucket, limit, windowSeconds, now) {
  await enforce(db, now, [[bucket, limit, windowSeconds]]);
}
function guardedUpsert(db, now, rules, i) {
  const [bucket, max, w] = rules[i];
  const params = [bucket, windowStart(now, w)];
  let guard = "changes() = 1";
  let own = "";
  if (i === 0) {
    params.push(max);
    own = " WHERE NOT (rate.win = excluded.win AND rate.count >= ?3)";
    const others = rules.slice(1).map(([b, m, wo]) => {
      params.push(b, windowStart(now, wo), m);
      const n = params.length;
      return `NOT EXISTS (SELECT 1 FROM rate r WHERE r.bucket = ?${n - 2} AND r.win = ?${n - 1} AND r.count >= ?${n})`;
    });
    guard = others.length ? others.join(" AND ") : "?3 >= 1";
  }
  const sql = `INSERT INTO rate (bucket, win, count) SELECT ?1, ?2, 1 WHERE ${guard}
  ON CONFLICT (bucket) DO UPDATE SET
    count = CASE WHEN rate.win = excluded.win THEN rate.count + 1 ELSE 1 END,
    win = excluded.win${own}
  RETURNING count`;
  return db.prepare(sql).bind(...params);
}
async function count(db, now, rules) {
  if (rules.length === 0) return 0;
  const results = await db.batch(rules.map((_, i) => guardedUpsert(db, now, rules, i)));
  if (results[0]?.results.length) return 0;
  const rows = await db.prepare("SELECT bucket, win, count FROM rate WHERE bucket IN (SELECT value FROM json_each(?1))").bind(JSON.stringify(rules.map(([b]) => b))).all();
  let wait = 0;
  for (const [bucket, max, w] of rules) {
    const row = rows.results.find((r) => r.bucket === bucket);
    if (row && row.win === windowStart(now, w) && row.count >= max) wait = Math.max(wait, retryAfter(now, w));
  }
  return Math.max(1, wait);
}
async function enforce(db, now, rules) {
  const wait = await count(db, now, rules);
  if (wait > 0) throw new HttpError(429, "rate_limited", wait);
}
function minuteLimit(db, binding, bucket, max, now) {
  return minuteLimits(db, now, [[binding, bucket, max]]);
}
async function minuteLimits(db, now, rules) {
  const inD1 = [];
  for (const [binding, bucket, max] of rules) {
    if (!binding) {
      inD1.push([bucket, max, 60]);
      continue;
    }
    const { success } = await binding.limit({ key: bucket });
    if (!success) throw new HttpError(429, "rate_limited", 60);
  }
  await enforce(db, now, inD1);
}
async function add(db, bucket, amount, windowSeconds, now) {
  const row = await db.prepare(
    `INSERT INTO rate (bucket, win, count) VALUES (?1, ?2, ?3)
  ON CONFLICT (bucket) DO UPDATE SET
    count = CASE WHEN rate.win = excluded.win THEN rate.count + excluded.count ELSE excluded.count END,
    win = excluded.win
  RETURNING count`
  ).bind(bucket, windowStart(now, windowSeconds), Math.max(0, Math.round(amount))).first();
  return row?.count ?? 0;
}
async function current(db, bucket, windowSeconds, now) {
  const row = await db.prepare("SELECT win, count FROM rate WHERE bucket = ?1").bind(bucket).first();
  return row && row.win === windowStart(now, windowSeconds) ? row.count : 0;
}
function envName(key) {
  return "RATE_" + key.replace(/([a-z0-9])([A-Z])/g, "$1_$2").toUpperCase();
}
function configured(env, defaults) {
  const vars = env;
  const out = { ...defaults };
  for (const key of Object.keys(defaults)) {
    const raw = vars[envName(key)];
    if (typeof raw !== "string" || !/^\d{1,7}$/.test(raw.trim())) continue;
    const n = Number(raw.trim());
    if (n >= 1 && n <= 1e6) out[key] = n;
  }
  return out;
}
var LIMITS = {
  /** Requests per minute from one IP address. */
  ipPerMinute: 120,
  /** Requests per minute for one sync key (or feed key). */
  keyPerMinute: 60,
  /** Emails per day to one import address. */
  mailPerDay: 25,
  /** Inbox registrations per hour from one IP (stops code squatting). */
  inboxPerHour: 10,
  /** New live pages per hour from one IP. */
  sharesPerHour: 20
};
function limits(env) {
  return configured(env, LIMITS);
}

// src/airports.ts
var LIST = [
  "AAA AAC AAE AAF AAH AAL AAM AAN AAO AAP AAQ AAR AAT AAX AAY AAZ ABA ABB ABC ABD ABE ABF ABI ABJ",
  "ABK ABL ABM ABN ABQ ABR ABS ABT ABV ABX ABY ABZ ACA ACC ACD ACE ACF ACH ACI ACJ ACK ACN ACP ACR",
  "ACT ACV ACX ACY ACZ ADA ADB ADD ADE ADF ADH ADJ ADK ADL ADM ADP ADQ ADS ADT ADU ADW ADX ADY ADZ",
  "AEA AEB AEG AEH AEO AEP AER AES AET AEU AEX AEY AFA AFL AFS AFT AFW AFY AFZ AGA AGB AGC AGE AGF",
  "AGH AGI AGJ AGN AGP AGQ AGR AGS AGT AGU AGV AGX AGZ AHB AHE AHN AHO AHS AHU AIA AIK AIN AIS AIT",
  "AIU AIZ AJA AJF AJI AJK AJL AJN AJR AJU AJY AKA AKB AKC AKD AKF AKH AKI AKJ AKK AKL AKN AKO AKP",
  "AKR AKS AKT AKU AKV AKW AKX AKY ALA ALB ALC ALF ALG ALH ALI ALJ ALL ALM ALO ALP ALR ALS ALU ALW",
  "ALY AMA AMB AMC AMD AMH AMI AMM AMQ AMS AMV AMZ ANB ANC AND ANE ANF ANG ANI ANK ANM ANN ANP ANQ",
  "ANR ANS ANU ANV ANX AOC AOE AOG AOH AOI AOJ AOK AOL AOO AOP AOR AOT APA APC APF APG APK APL APN",
  "APO APW APZ AQA AQB AQG AQI AQJ AQP ARA ARB ARC ARD ARE ARH ARI ARK ARM ARN ARR ART ARU ARV ARW",
  "ASA ASB ASD ASE ASF ASH ASI ASJ ASK ASM ASO ASP ASR AST ASU ASV ASW ATA ATB ATC ATD ATF ATH ATJ",
  "ATK ATL ATM ATO ATQ ATR ATW ATY ATZ AUA AUC AUF AUG AUH AUK AUO AUQ AUR AUS AUU AUW AUX AUY AVA",
  "AVB AVI AVK AVL AVN AVO AVP AVR AVV AVW AVX AWA AWD AWK AWZ AXA AXD AXJ AXK AXM AXP AXR AXT AXU",
  "AYK AYO AYP AYQ AYT AZA AZD AZI AZN AZO AZR AZS BAB BAD BAF BAG BAH BAI BAL BAQ BAS BAU BAV BAX",
  "BAY BAZ BBA BBG BBH BBI BBJ BBK BBL BBM BBN BBO BBP BBQ BBR BBS BBT BBU BBX BCA BCD BCE BCH BCI",
  "BCL BCM BCN BCO BCT BDA BDB BDD BDE BDH BDJ BDL BDM BDN BDO BDP BDQ BDR BDS BDT BDU BEB BEC BED",
  "BEF BEG BEI BEJ BEK BEL BEM BEN BEO BEP BEQ BES BET BEU BEV BEW BEX BEY BEZ BFD BFE BFF BFH BFI",
  "BFJ BFK BFL BFM BFN BFO BFP BFS BFT BFV BFW BFX BGA BGC BGE BGF BGG BGI BGM BGO BGR BGW BGX BGY",
  "BGZ BHB BHD BHE BHG BHH BHI BHJ BHK BHM BHN BHO BHP BHQ BHR BHS BHU BHV BHW BHX BHY BIA BID BIF",
  "BIG BIK BIL BIM BIN BIO BIQ BIR BIS BIU BIX BIY BJA BJB BJC BJF BJH BJI BJL BJM BJO BJP BJR BJU",
  "BJV BJX BJZ BKA BKB BKC BKD BKG BKH BKI BKK BKL BKM BKO BKQ BKS BKW BKY BKZ BLA BLB BLE BLF BLG",
  "BLH BLI BLJ BLK BLL BLQ BLR BLT BLV BLZ BMA BMC BMD BME BMG BMI BMK BMM BMO BMP BMT BMU BMV BMW",
  "BMX BMY BNA BND BNE BNI BNK BNN BNO BNP BNS BNU BNX BOA BOB BOC BOD BOG BOH BOI BOJ BOM BON BOO",
  "BOR BOS BOU BOW BOY BPC BPE BPF BPG BPM BPN BPS BPT BPX BPY BQA BQB BQH BQJ BQK BQL BQN BQS BQT",
  "BQU BRA BRC BRD BRE BRI BRK BRL BRM BRN BRO BRQ BRR BRS BRT BRU BRV BRW BRX BSA BSB BSC BSD BSF",
  "BSG BSJ BSK BSL BSR BST BSU BSX BTC BTE BTH BTI BTJ BTK BTM BTR BTS BTT BTU BTV BTW BTZ BUA BUC",
  "BUD BUF BUG BUI BUJ BUN BUO BUP BUQ BUR BUS BUX BUZ BVA BVB BVC BVE BVG BVH BVI BVS BVY BWA BWB",
  "BWE BWF BWG BWH BWI BWK BWN BWO BWT BWU BXB BXE BXG BXH BXK BXN BXO BXR BXU BXY BYC BYF BYH BYJ",
  "BYK BYM BYN BYO BYR BYS BYT BYU BZA BZE BZG BZH BZI BZK BZL BZN BZO BZR BZU BZV BZY BZZ CAB CAC",
  "CAE CAF CAG CAH CAI CAJ CAK CAL CAN CAP CAQ CAR CAT CAU CAW CAX CAY CAZ CBB CBD CBE CBG CBH CBJ",
  "CBL CBM CBN CBO CBQ CBR CBT CBU CBV CCA CCC CCF CCH CCI CCJ CCK CCL CCM CCN CCP CCR CCS CCU CCV",
  "CCZ CDA CDB CDC CDG CDJ CDN CDP CDR CDS CDU CDV CDW CEB CEC CED CEE CEF CEG CEI CEJ CEK CEM CEN",
  "CEQ CER CES CET CEU CEW CEZ CFB CFC CFD CFE CFG CFK CFN CFO CFR CFS CFU CGB CGD CGF CGH CGI CGJ",
  "CGK CGM CGN CGO CGP CGQ CGR CGX CGZ CHA CHC CHF CHG CHH CHM CHN CHO CHQ CHR CHS CHT CHU CHX CHY",
  "CIA CIC CID CIF CIH CIJ CIK CIO CIP CIS CIT CIU CIW CIX CIY CIZ CJA CJB CJC CJJ CJL CJM CJN CJS",
  "CJU CKB CKC CKG CKH CKL CKS CKT CKV CKY CKZ CLD CLE CLJ CLL CLM CLN CLO CLQ CLS CLT CLV CLW CLY",
  "CLZ CMA CMB CME CMF CMG CMH CMI CMJ CMK CMN CMP CMR CMU CMW CMX CNB CNC CND CNF CNG CNI CNJ CNL",
  "CNM CNP CNQ CNS CNW CNX CNY COC COD COE COF COG COH COJ COK CON COO COQ COR COS COT COU COX COZ",
  "CPA CPB CPC CPD CPE CPH CPQ CPR CPT CPV CPX CQD CQF CQM CRA CRC CRD CRE CRI CRK CRL CRM CRP CRQ",
  "CRV CRW CRZ CSA CSB CSF CSG CSH CSK CSM CSO CSX CSY CSZ CTA CTB CTC CTD CTG CTH CTL CTM CTN CTS",
  "CTT CTU CTY CUA CUC CUE CUF CUH CUL CUM CUN CUP CUQ CUR CUT CUU CUZ CVF CVG CVJ CVM CVN CVO CVQ",
  "CVS CVT CVU CWA CWB CWC CWE CWI CWL CWT CXA CXB CXH CXJ CXL CXO CXP CXR CYA CYB CYF CYI CYO CYP",
  "CYR CYS CYT CYU CYW CYX CYZ CZA CZE CZF CZL CZM CZS CZU CZX DAB DAC DAD DAL DAM DAN DAR DAT DAU",
  "DAV DAX DAY DBA DBB DBD DBM DBN DBO DBQ DBT DBV DCA DCF DCI DCM DCT DCY DDC DDG DEA DEB DEC DED",
  "DEF DEL DEM DEN DES DET DEZ DFW DGE DGL DGO DGT DHA DHF DHI DHM DHN DHR DHT DIA DIB DIE DIG DIJ",
  "DIK DIL DIN DIR DIS DIU DIY DJB DJE DJG DJJ DJO DKI DKK DKR DKS DLA DLC DLD DLE DLF DLG DLH DLI",
  "DLM DLS DLU DLY DLZ DMA DMB DMD DME DMK DMM DMT DMU DNA DND DNH DNK DNL DNN DNP DNR DNV DNZ DOD",
  "DOG DOK DOL DOM DOP DOU DOV DOY DPA DPL DPO DPS DQA DRB DRE DRG DRI DRJ DRK DRO DRS DRT DRW DSA",
  "DSD DSE DSI DSK DSM DSN DSO DTA DTB DTD DTE DTI DTM DTN DTW DUB DUC DUD DUE DUG DUJ DUM DUR DUS",
  "DUT DVL DVO DVT DWB DWC DWH DXB DXR DYG DYL DYR DYS DYU DZA DZN DZO EAA EAE EAM EAS EAT EAU EBA",
  "EBB EBD EBG EBJ EBL EBM EBU ECA ECG ECN ECP EDF EDI EDL EDM EDO EDR EDW EEK EEN EFD EFL EGC EGE",
  "EGH EGM EGN EGO EGS EGV EGX EHL EHM EIB EIE EIK EIL EIN EIS EIY EJA EJH EKB EKN EKO EKT ELB ELC",
  "ELD ELF ELG ELH ELI ELM ELO ELP ELQ ELS ELT ELU ELV ELY EMA EMD EME EMK EML EMN EMP ENA ENC END",
  "ENE ENF ENH ENK ENS ENT ENU ENV ENW ENY EOH EOI EOK EOR EOZ EPA EPL EPR EPU EQS ERC ERF ERG ERH",
  "ERI ERM ERN ERS ERV ERZ ESB ESC ESD ESE ESF ESG ESH ESK ESL ESM ESN ESR ESS ESU ETH ETR ETZ EUA",
  "EUF EUG EUM EUN EUQ EUX EVE EVG EVN EVV EVW EVX EWB EWK EWN EWR EXT EYK EYP EYW EZE EZS EZV FAA",
  "FAB FAE FAF FAI FAJ FAN FAO FAR FAT FAV FAY FAZ FBA FBD FBE FBG FBK FBM FBR FBU FCA FCB FCM FCN",
  "FCO FCS FDF FDH FDO FDU FDY FEG FEL FEN FEZ FFA FFD FFO FFT FFU FGI FGU FHU FIE FIG FIH FIZ FJR",
  "FKB FKI FKJ FKL FKQ FKS FLA FLD FLF FLG FLL FLN FLO FLR FLS FLV FLW FLZ FMA FME FMH FMI FMM FMN",
  "FMO FMY FNA FNC FNI FNJ FNL FNR FNT FNU FOC FOD FOE FOG FOK FOM FON FOR FOS FPO FPR FRA FRC FRD",
  "FRE FRG FRI FRJ FRL FRN FRO FRS FRU FRW FRY FRZ FSC FSD FSI FSM FSP FST FTA FTE FTI FTK FTU FTW",
  "FTX FTY FUE FUG FUJ FUK FUL FUN FUO FUT FWA FWH FXE FXO FYT FYU FYV FZO GAD GAE GAF GAH GAI GAJ",
  "GAL GAM GAN GAO GAQ GAS GAU GAY GBA GBB GBD GBE GBJ GBK GBT GBZ GCC GCH GCI GCJ GCK GCM GCN GDE",
  "GDL GDN GDO GDQ GDT GDV GDW GDX GDZ GEA GED GEG GEL GEO GER GES GET GEV GEX GFF GFK GFL GFN GFO",
  "GFR GFY GGE GGG GGM GGS GGT GGW GHA GHB GHC GHF GHT GHU GIB GIC GIF GIG GIL GIR GIS GIU GIZ GJA",
  "GJL GJM GJR GJT GKA GKE GKK GKL GKN GLA GLD GLF GLH GLI GLK GLO GLS GLT GLV GLZ GMA GMB GMD GME",
  "GML GMP GMR GMV GMZ GNA GNB GND GNI GNM GNR GNS GNT GNV GNY GNZ GOA GOB GOH GOI GOJ GOM GON GOP",
  "GOQ GOR GOT GOU GOV GOZ GPA GPB GPI GPL GPO GPS GPT GPZ GQQ GRB GRF GRI GRJ GRK GRM GRO GRP GRQ",
  "GRR GRS GRU GRW GRX GRY GRZ GSB GSE GSI GSJ GSO GSP GSQ GST GTE GTF GTI GTN GTO GTR GUA GUB GUC",
  "GUF GUI GUJ GUL GUM GUP GUQ GUR GUS GUT GUW GUX GVA GVL GVR GVT GVX GWD GWE GWL GWO GWT GWY GXF",
  "GXG GXH GXQ GYA GYD GYE GYG GYI GYL GYM GYN GYR GYS GYU GYY GZA GZM GZO GZP GZT GZW HAA HAC HAD",
  "HAH HAJ HAK HAM HAN HAO HAQ HAR HAS HAU HAV HAW HBA HBE HBG HBR HBX HCN HCQ HCR HCW HDD HDF HDG",
  "HDH HDI HDM HDN HDR HDS HDY HEA HEH HEI HEK HEL HEM HER HET HEW HEX HFA HFD HFE HFN HFS HFT HGA",
  "HGD HGE HGH HGL HGN HGO HGR HGS HGU HHE HHH HHI HHN HHP HHQ HHR HIA HIB HID HIF HII HIJ HIN HIO",
  "HIR HIW HJJ HJR HKD HKG HKK HKN HKT HKY HLA HLD HLF HLG HLH HLJ HLN HLP HLR HLT HLZ HMA HMB HME",
  "HMI HMJ HMN HMO HMR HMV HNA HND HNH HNL HNM HNS HOA HOB HOD HOE HOF HOG HOH HOK HOM HON HOP HOQ",
  "HOR HOS HOT HOU HOV HOX HPA HPB HPH HPN HQM HRB HRE HRG HRI HRK HRL HRM HRO HRS HRT HSG HSH HSK",
  "HSL HSN HSS HST HSV HSZ HTA HTG HTI HTL HTN HTS HTY HUA HUE HUF HUH HUI HUL HUN HUQ HUS HUT HUU",
  "HUV HUW HUX HUY HUZ HVA HVB HVD HVG HVN HVR HWD HWN HWO HYA HYC HYG HYN HYS HYV HZB HZG HZH HZK",
  "HZL IAA IAB IAD IAG IAH IAM IAN IAO IAR IAS IBA IBB IBE IBP IBR IBZ ICC ICI ICK ICN ICT IDA IDR",
  "IDY IEG IES IEV IFH IFJ IFL IFN IFO IGA IGB IGD IGG IGL IGR IGS IGT IGU IHC IHR IIA IIL IJK IKA",
  "IKB IKI IKK IKO IKS IKT ILD ILF ILG ILI ILM ILN ILO ILP ILQ ILR ILU ILY ILZ IMB IMF IMK IMM IMP",
  "IMT IND ING INH INI INK INL INN INO INQ INS INT INU INV INW INZ IOA IOM IOR IOS IOW IPA IPC IPH",
  "IPI IPL IPN IPT IQA IQM IQN IQQ IQT IRA IRB IRC IRD IRG IRI IRJ IRK IRP IRZ ISA ISC ISE ISG ISJ",
  "ISK ISL ISM ISN ISO ISP ISU ISW ITA ITB ITH ITM ITO ITR IUE IVA IVC IVL IVR IWA IWJ IWO IWS IXA",
  "IXB IXC IXD IXE IXG IXH IXI IXJ IXK IXL IXM IXP IXR IXS IXU IXV IXW IXY IXZ IYK IZA IZO IZT JAA",
  "JAB JAC JAD JAF JAG JAI JAK JAL JAN JAP JAR JAU JAV JAX JBQ JBR JCB JCH JCI JCK JCR JDF JDG JDH",
  "JDO JDZ JED JEE JEF JEG JER JFK JFR JGA JGD JGN JGO JGS JHB JHG JHM JHQ JHS JHW JIB JIJ JIK JIM",
  "JIQ JIU JIW JJI JJM JJN JJU JKG JKH JKL JKR JLN JLR JMK JMO JMS JMU JNB JNG JNI JNN JNS JNU JNX",
  "JNZ JOE JOG JOH JOI JOK JOL JON JOS JOT JPA JPR JQA JQE JRA JRB JRF JRH JRO JSA JSH JSI JSM JSR",
  "JST JSU JSY JTC JTR JTY JUB JUH JUI JUJ JUL JUM JUV JUZ JVA JVL JWA JWN JXA JXN JYR JYV JZH KAA",
  "KAB KAC KAD KAG KAI KAJ KAL KAN KAO KAR KAT KAU KAW KAX KBL KBP KBQ KBR KBS KBV KBZ KCA KCH KCK",
  "KCM KCO KCT KCZ KDD KDH KDI KDL KDM KDO KDT KDU KDV KDX KDY KED KEF KEJ KEL KEM KEN KEP KER KET",
  "KEV KEW KEY KFA KFE KFG KFP KFS KGA KGC KGD KGE KGF KGG KGI KGJ KGK KGL KGO KGP KGS KGT KHC KHD",
  "KHE KHG KHH KHI KHJ KHK KHM KHN KHS KHT KHV KHW KHY KID KIF KIH KIJ KIK KIM KIN KIO KIR KIS KIT",
  "KIV KIW KIX KJA KJI KJK KJP KKA KKC KKE KKH KKJ KKN KKR KKS KKW KKX KLC KLD KLF KLG KLH KLI KLM",
  "KLN KLO KLR KLS KLU KLV KLW KLX KLZ KMA KMC KME KMG KMH KMI KMJ KMN KMO KMP KMQ KMS KMU KMV KMW",
  "KNA KND KNF KNG KNH KNO KNP KNQ KNS KNU KNW KNX KOA KOC KOE KOI KOJ KOK KOP KOQ KOS KOT KOU KOV",
  "KOW KPC KPN KPO KPV KQA KQT KRB KRF KRH KRI KRK KRL KRN KRO KRP KRR KRS KRT KRW KRY KRZ KSA KSC",
  "KSD KSF KSH KSI KSJ KSK KSL KSM KSN KSO KSQ KSS KSU KSY KSZ KTA KTD KTE KTF KTG KTI KTL KTM KTN",
  "KTP KTQ KTR KTS KTT KTU KTW KUA KUC KUD KUF KUG KUH KUK KUL KUM KUN KUO KUT KUU KUV KVA KVB KVC",
  "KVD KVG KVK KVL KVM KVR KVX KWA KWE KWG KWI KWJ KWK KWL KWM KWN KWT KWZ KXE KXF KXK KYA KYD KYE",
  "KYI KYK KYP KYS KYU KYZ KZC KZG KZI KZN KZO KZR KZS LAA LAD LAE LAF LAI LAJ LAK LAL LAM LAN LAO",
  "LAP LAQ LAR LAS LAU LAW LAX LAY LAZ LBA LBB LBC LBD LBE LBF LBG LBI LBJ LBL LBQ LBR LBS LBT LBU",
  "LBV LBW LBX LBY LBZ LCA LCC LCE LCG LCH LCJ LCK LCL LCQ LCX LCY LDB LDE LDG LDH LDI LDJ LDK LDN",
  "LDS LDU LDV LDX LDY LEA LEB LEC LED LEH LEI LEJ LEK LEL LEN LEQ LER LET LEU LEV LEW LEX LEY LFB",
  "LFI LFK LFM LFR LFT LFW LGA LGB LGC LGG LGH LGI LGK LGL LGO LGP LGS LGU LGW LHA LHE LHG LHR LHS",
  "LHV LHW LID LIF LIG LIH LII LIL LIM LIN LIO LIP LIQ LIR LIS LIT LIW LIX LIY LJA LJG LJN LJU LKB",
  "LKG LKH LKL LKN LKO LKP LKV LKY LKZ LLA LLE LLF LLI LLK LLU LLV LLW LLY LMA LME LMM LMN LMO LMP",
  "LMQ LMT LNA LNB LND LNE LNJ LNK LNN LNO LNR LNS LNY LNZ LOD LOE LOH LOK LOO LOP LOS LOT LOU LOV",
  "LOZ LPA LPB LPC LPD LPG LPI LPK LPL LPM LPP LPQ LPS LPT LPU LPX LPY LQM LRA LRD LRE LRF LRH LRL",
  "LRM LRR LRS LRT LRU LRV LSC LSE LSF LSH LSI LSL LSP LSQ LSS LST LSV LSW LSX LSY LSZ LTA LTD LTI",
  "LTK LTM LTN LTO LTQ LTS LTT LTX LUA LUD LUF LUG LUH LUK LUM LUN LUO LUP LUQ LUR LUV LUW LUX LUZ",
  "LVA LVI LVK LVM LVO LVP LVS LWB LWC LWK LWM LWN LWO LWR LWS LWT LWY LXA LXG LXR LXS LYA LYB LYC",
  "LYE LYG LYH LYI LYM LYN LYP LYR LYS LYU LYX LZC LZH LZN LZO LZR LZU LZY MAA MAB MAD MAE MAF MAG",
  "MAH MAJ MAK MAM MAN MAO MAQ MAR MAS MAT MAU MAX MAY MAZ MBA MBD MBE MBH MBJ MBL MBO MBS MBT MBU",
  "MBW MBX MBZ MCC MCE MCF MCG MCH MCI MCJ MCK MCL MCN MCO MCP MCS MCT MCU MCV MCW MCX MCY MCZ MDC",
  "MDE MDG MDI MDK MDL MDQ MDS MDT MDU MDW MDY MDZ MEA MEB MEC MED MEE MEG MEH MEI MEK MEL MEM MEN",
  "MEO MER MES MEU MEX MEY MFA MFD MFE MFG MFI MFJ MFK MFM MFN MFQ MFR MFU MFX MGA MGB MGC MGE MGF",
  "MGH MGJ MGL MGM MGN MGQ MGS MGT MGW MGY MGZ MHA MHC MHD MHG MHH MHK MHP MHQ MHR MHT MHU MHV MHX",
  "MHZ MIA MIB MID MIE MIG MII MIJ MIK MIM MIP MIR MIS MIU MIV MJA MJC MJD MJF MJI MJK MJL MJM MJN",
  "MJT MJV MJZ MKC MKE MKG MKK MKL MKM MKP MKQ MKR MKS MKU MKW MKY MKZ MLA MLB MLC MLE MLG MLI MLL",
  "MLM MLN MLO MLS MLU MLW MLX MLY MMB MMD MME MMG MMH MMI MMJ MMK MMO MMU MMX MMY MMZ MNB MNC MNF",
  "MNG MNI MNJ MNK MNL MNM MNR MNU MNX MNY MNZ MOA MOB MOC MOD MOE MOF MOG MOI MOJ MOL MON MOO MOQ",
  "MOT MOU MOV MOZ MPA MPH MPK MPL MPM MPN MPV MPW MPY MQC MQF MQH MQJ MQL MQM MQN MQP MQQ MQS MQT",
  "MQU MQX MQY MRB MRD MRE MRI MRK MRN MRO MRQ MRR MRS MRU MRV MRW MRX MRY MRZ MSA MSC MSE MSH MSJ",
  "MSL MSN MSO MSP MSQ MSR MSS MST MSU MSW MSY MSZ MTC MTF MTH MTJ MTK MTL MTM MTN MTR MTS MTT MTV",
  "MTY MTZ MUA MUB MUC MUD MUE MUH MUI MUK MUN MUO MUR MUS MUW MUX MUZ MVA MVB MVD MVF MVL MVP MVQ",
  "MVR MVS MVT MVV MVY MVZ MWA MWC MWD MWF MWH MWK MWL MWQ MWX MWZ MXB MXF MXH MXJ MXL MXM MXN MXP",
  "MXS MXT MXV MXX MXZ MYA MYB MYC MYD MYE MYG MYI MYJ MYL MYP MYQ MYR MYT MYU MYV MYW MYY MZB MZG",
  "MZH MZI MZJ MZK MZL MZM MZO MZP MZQ MZR MZT MZU MZV MZW NAA NAG NAH NAI NAJ NAK NAL NAN NAO NAP",
  "NAQ NAS NAT NAV NAW NAY NBC NBE NBG NBO NBS NBX NCA NCE NCG NCL NCN NCO NCR NCS NCU NCY NDB NDC",
  "NDG NDJ NDR NDU NDY NEC NEG NEL NER NEU NEV NEW NFG NFL NFO NGB NGE NGF NGI NGO NGQ NGS NGU NGX",
  "NGZ NHA NHD NHK NHT NHV NIB NIG NIM NIO NIP NIT NIU NJA NJC NJF NJK NKC NKG NKM NKT NKW NKX NLA",
  "NLC NLD NLF NLG NLK NLO NLP NLT NLV NMA NMB NMC NME NMS NMT NNA NNB NNG NNL NNM NNR NNT NNX NNY",
  "NOA NOB NOC NOD NOG NOJ NON NOP NOR NOS NOT NOU NOV NOZ NPA NPE NPL NPO NQA NQI NQN NQT NQU NQX",
  "NQY NRA NRD NRK NRL NRN NRR NRT NSE NSH NSI NSK NSN NSO NST NSY NTB NTD NTE NTI NTL NTN NTQ NTR",
  "NTT NTU NTX NTY NUE NUI NUL NUQ NUS NUW NUX NVA NVI NVK NVP NVS NVT NWA NWI NXX NYA NYE NYI NYK",
  "NYM NYO NYT NYU NYW NZA NZC NZH NZJ NZY OAA OAG OAH OAI OAJ OAK OAL OAM OAR OAS OAX OAZ OBC OBE",
  "OBF OBL OBN OBO OBS OBU OBY OCA OCC OCF OCJ OCN OCV OCW ODB ODE ODH ODN ODO ODS ODY OEM OER OES",
  "OFF OGD OGG OGL OGN OGS OGX OGZ OHA OHD OHE OHO OIA OIM OIR OIT OJC OKA OKC OKD OKE OKF OKI OKJ",
  "OKM OKN OKO OKR OKU OKY OLA OLB OLC OLF OLJ OLM OLP OLS OLV OLZ OMA OMB OMC OMD OME OMF OMH OMI",
  "OMO OMR OMS OND ONG ONJ ONK ONO ONP ONQ ONS ONT ONX OOK OOL OOM OPF OPO OPS OPU ORA ORB ORD ORE",
  "ORF ORG ORH ORJ ORK ORL ORN ORP ORT ORU ORV ORW ORX ORY OSC OSD OSF OSH OSI OSK OSL OSM OSN OSP",
  "OSR OSS OST OSU OSW OSY OTH OTI OTK OTP OTR OTU OTZ OUA OUD OUE OUH OUK OUL OUZ OVA OVB OVD OVG",
  "OVR OVS OWB OWD OXB OXC OXF OXR OYA OYE OYK OYL OYO OYP OZA OZC OZG OZH OZP OZZ PAA PAB PAC PAD",
  "PAE PAG PAH PAJ PAM PAN PAO PAP PAQ PAS PAT PAV PAX PAZ PBC PBD PBF PBG PBH PBI PBJ PBL PBM PBN",
  "PBO PBP PBR PBU PBZ PCB PCF PCL PCN PCP PCR PDA PDG PDK PDL PDO PDP PDS PDT PDV PDX PEA PED PEE",
  "PEF PEG PEH PEI PEK PEM PEN PEQ PER PES PET PEU PEV PEW PEX PEZ PFB PFJ PFN PFO PFQ PFR PGA PGD",
  "PGF PGH PGK PGU PGV PGX PHA PHB PHC PHD PHE PHF PHK PHL PHN PHS PHW PHX PHY PIA PIB PID PIE PIF",
  "PIH PIK PIL PIM PIN PIO PIP PIR PIS PIT PIU PIX PIZ PJA PJC PJG PJM PKA PKB PKC PKE PKG PKH PKK",
  "PKN PKP PKR PKU PKV PKW PKY PKZ PLD PLH PLL PLM PLN PLO PLP PLQ PLS PLU PLV PLW PLX PLZ PMA PMB",
  "PMC PMD PMF PMG PMI PMK PML PMO PMQ PMR PMS PMV PMW PMY PMZ PNA PNB PNC PNE PNH PNI PNK PNL PNP",
  "PNQ PNR PNS PNT PNV PNY PNZ POA POB POC POE POF POG POI POJ POL POM POO POP POR POS POT POW POX",
  "POZ PPB PPC PPE PPG PPK PPL PPM PPN PPP PPQ PPS PPT PPW PQC PQI PQQ PRA PRC PRG PRH PRI PRM PRN",
  "PRP PRQ PRU PRV PRY PRZ PSA PSC PSD PSE PSG PSH PSI PSJ PSL PSM PSO PSP PSR PSS PSU PSX PSY PSZ",
  "PTA PTB PTF PTG PTH PTJ PTK PTM PTP PTU PTX PTY PTZ PUB PUC PUD PUE PUF PUG PUJ PUQ PUR PUS PUU",
  "PUW PUY PUZ PVA PVC PVD PVG PVH PVK PVL PVO PVR PVS PVU PWA PWK PWM PWQ PWT PXH PXM PXO PXR PXU",
  "PYE PYH PYJ PYM PYR PYY PZB PZE PZH PZI PZO PZS PZU PZY QBC QCJ QCY QDJ QEF QFO QGU QHR QIG QJB",
  "QLA QLD QLF QLR QLS QLT QNC QNJ QNV QOW QPA QPD QPG QPS QRA QRC QRO QRW QSA QSC QSF QSR QUO QUY",
  "QXH QYD RAB RAC RAE RAH RAI RAJ RAK RAL RAM RAO RAP RAR RAS RAT RAZ RBA RBB RBD RBE RBK RBL RBM",
  "RBQ RBR RBV RBX RBY RCA RCB RCH RCL RCO RCQ RCS RCU RCY RDC RDD RDG RDM RDN RDO RDR RDS RDU RDZ",
  "REB REC REG REL REN REP RER RES RET REU REX REY RFD RFP RFS RGA RGI RGK RGL RGN RGO RGS RGT RHD",
  "RHE RHI RHO RHP RIA RIB RIC RIL RIN RIS RIV RIW RIX RIY RJA RJH RJK RJL RJN RKD RKE RKH RKP RKS",
  "RKT RKV RKZ RLG RLK RMA RME RMF RMG RMI RMK RML RMQ RMS RMY RNA RNB RND RNE RNI RNJ RNL RNN RNO",
  "RNS RNT ROA ROB ROC ROD ROI ROK ROO ROP ROR ROS ROT ROV ROW ROZ RPB RPN RPR RRG RRK RRS RSA RSD",
  "RSH RSS RST RSU RSW RTA RTB RTG RTM RTS RTW RUA RUD RUH RUI RUK RUM RUN RUS RUT RVA RVD RVE RVK",
  "RVN RVS RVT RVV RVY RWI RWL RWN RXS RYB RYG RYK RYN RZA RZE RZP RZR SAA SAB SAC SAD SAF SAH SAK",
  "SAL SAN SAP SAQ SAT SAV SAW SAY SBA SBB SBD SBG SBK SBL SBM SBN SBP SBR SBS SBU SBW SBY SBZ SCC",
  "SCE SCF SCH SCI SCK SCL SCM SCN SCO SCQ SCS SCT SCU SCV SCW SCY SCZ SDB SDD SDE SDF SDG SDJ SDK",
  "SDL SDM SDN SDP SDQ SDR SDS SDT SDU SDV SDX SDY SEA SEB SEE SEF SEH SEK SEM SEN SEP SEU SEY SEZ",
  "SFA SFB SFC SFD SFE SFF SFH SFJ SFK SFL SFN SFO SFQ SFS SFT SFZ SGC SGD SGE SGF SGH SGN SGO SGR",
  "SGU SGV SGX SGY SGZ SHA SHB SHD SHE SHG SHH SHI SHJ SHL SHM SHN SHP SHR SHT SHV SHW SHX SHY SIA",
  "SID SIF SIG SIJ SIK SIN SIP SIQ SIR SIS SIT SIU SJC SJD SJE SJI SJJ SJK SJL SJO SJP SJT SJU SJW",
  "SJY SJZ SKA SKB SKD SKE SKF SKG SKH SKK SKN SKO SKP SKS SKT SKU SKV SKX SKY SKZ SLA SLC SLD SLE",
  "SLF SLH SLJ SLK SLL SLM SLN SLP SLQ SLU SLV SLW SLX SLY SLZ SMA SMD SME SMF SMI SMK SML SMN SMO",
  "SMQ SMR SMS SMV SMW SMX SMZ SNA SNC SNE SNF SNN SNO SNP SNR SNU SNV SNW SNY SNZ SOB SOC SOD SOF",
  "SOG SOJ SOM SON SOO SOP SOQ SOT SOU SOW SOY SOZ SPB SPC SPD SPF SPG SPI SPJ SPM SPN SPP SPR SPS",
  "SPU SPW SPY SQG SQH SQL SQO SQQ SQR SQW SQZ SRA SRE SRG SRH SRI SRJ SRN SRP SRQ SRT SRX SRY SRZ",
  "SSA SSC SSE SSG SSH SSI SSJ SSN SSR SST SSY SSZ STA STB STC STD STE STG STI STJ STK STL STM STN",
  "STP STR STS STT STV STW STX STY STZ SUA SUB SUF SUG SUI SUJ SUL SUN SUR SUS SUU SUV SUX SUY SVA",
  "SVB SVD SVG SVH SVI SVJ SVL SVN SVO SVP SVQ SVU SVW SVX SVZ SWA SWD SWF SWJ SWO SWP SWQ SWS SWT",
  "SWU SWX SXB SXF SXI SXL SXM SXO SXQ SXR SXV SXX SXZ SYA SYD SYH SYJ SYM SYO SYP SYQ SYR SYS SYT",
  "SYU SYW SYX SYY SYZ SZA SZB SZF SZG SZJ SZK SZL SZR SZS SZT SZV SZW SZX SZZ TAB TAC TAE TAF TAG",
  "TAH TAI TAK TAM TAO TAP TAR TAS TAT TAY TAZ TBB TBG TBH TBI TBJ TBN TBO TBP TBS TBT TBU TBW TBZ",
  "TCA TCB TCC TCE TCG TCH TCL TCM TCN TCO TCP TCQ TCS TCX TCZ TDD TDG TDJ TDL TDR TDX TEA TEB TEC",
  "TED TEE TEF TEM TEN TEQ TER TET TEU TEX TEZ TFF TFN TFS TGA TGD TGG TGH TGI TGJ TGK TGM TGO TGP",
  "TGR TGT TGU TGZ THE THF THG THL THN THO THQ THR THS THU THX THZ TIA TID TIE TIF TIH TII TIJ TIK",
  "TIM TIN TIP TIQ TIR TIU TIV TIW TIX TIY TIZ TJA TJG TJH TJI TJK TJL TJM TJQ TJS TJU TJV TKA TKC",
  "TKD TKF TKG TKH TKJ TKK TKN TKP TKQ TKS TKT TKU TKX TLA TLC TLD TLE TLH TLJ TLL TLM TLN TLQ TLS",
  "TLU TLV TMA TMB TMC TME TMG TMI TMJ TML TMM TMN TMO TMP TMR TMS TMT TMU TMW TMX TNA TNC TND TNE",
  "TNF TNG TNH TNI TNJ TNM TNN TNR TNT TNX TOA TOB TOC TOD TOE TOF TOG TOH TOJ TOL TOM TOO TOP TOS",
  "TOT TOU TOW TOY TPA TPC TPE TPJ TPL TPN TPP TPQ TPS TQD TQQ TRA TRC TRD TRE TRF TRG TRI TRK TRM",
  "TRN TRO TRQ TRR TRS TRU TRV TRW TRZ TSA TSB TSE TSF TSH TSJ TSL TSN TSR TST TSU TSV TSX TSY TTA",
  "TTB TTD TTE TTG TTH TTI TTJ TTN TTQ TTR TTT TTU TUA TUB TUC TUD TUF TUG TUI TUK TUL TUN TUO TUP",
  "TUR TUS TUU TUV TVA TVC TVF TVI TVL TVU TVY TWB TWF TWT TWU TWZ TXG TXK TXL TXN TYF TYL TYM TYN",
  "TYR TYS TZL TZR TZX UAB UAH UAI UAK UAM UAP UAQ UAR UAS UBA UBB UBJ UBP UCK UCT UDD UDI UDJ UDR",
  "UEL UEO UET UFA UGA UGC UGN UGO UHE UIB UIH UII UIK UIN UIO UIP UJE UKA UKB UKK UKS UKX ULA ULB",
  "ULD ULG ULH ULK ULN ULO ULP ULQ ULU ULV ULY ULZ UMD UME UMR UMS UMU UNA UND UNG UNI UNK UNN UNT",
  "UOS UPB UPG UPN UPP URA URC URD URE URG URJ URO URS URT URY USA USH USI USK USM USN USQ USR USS",
  "UST USU UTA UTC UTH UTI UTK UTM UTN UTO UTP UTS UTT UTW UUA UUD UUK UUS UVA UVE UVF UYL UYN UYU",
  "UZU VAA VAD VAF VAG VAI VAK VAL VAM VAN VAO VAR VAS VAV VAW VBA VBG VBP VBS VBV VBY VCA VCD VCE",
  "VCL VCP VCR VCS VCT VCV VDA VDB VDC VDE VDH VDM VDP VDR VDS VDZ VEE VEL VER VEY VFA VGA VGD VGO",
  "VGT VGZ VHC VHM VHY VIC VIE VIG VII VIJ VIL VIN VIR VIS VIT VIX VIY VKG VKO VKT VLC VLD VLG VLI",
  "VLL VLM VLN VLR VLS VLU VLV VLY VME VMU VNA VNC VNE VNO VNS VNT VNX VNY VOD VOG VOH VOK VOL VOZ",
  "VPE VPN VPS VPY VQQ VQS VRA VRB VRC VRE VRK VRL VRN VRO VRU VRY VSA VSE VSG VST VTB VTE VTM VTU",
  "VTZ VUP VUS VVC VVI VVO VVZ VXC VXE VXO VYS WAA WAE WAF WAG WAI WAL WAM WAQ WAR WAT WAW WBG WBM",
  "WBQ WBU WBW WCH WDH WDR WEF WEH WEI WFI WFK WGA WGE WGP WHF WHK WHP WIC WIE WIL WIN WIO WIR WJR",
  "WJU WKA WKF WKJ WKK WKL WLD WLG WLH WLK WLS WMA WME WMI WMN WMO WMP WMR WMX WNA WNN WNP WNR WNS",
  "WNZ WOE WOL WOT WPB WPR WPU WRB WRE WRG WRI WRL WRO WRT WRY WRZ WSD WSN WSO WSP WSR WST WSY WSZ",
  "WTA WTB WTK WTN WTS WTZ WUA WUH WUN WUS WUU WUX WUZ WVB WVK WVN WWD WWK WXN WYA WYE WYN WYS XAB",
  "XAP XAU XBE XBJ XCH XCR XCZ XFN XFW XGN XGR XIC XIL XIY XJD XJM XKH XKS XLB XLS XMC XME XMH XMN",
  "XMS XMW XMY XNA XNN XOG XQC XQP XRH XRY XSB XSC XSD XSI XSP XTG XTL XUZ XVS XYA XYE YAA YAB YAC",
  "YAG YAI YAK YAM YAO YAP YAT YAX YAY YAZ YBB YBC YBE YBG YBI YBK YBL YBO YBP YBR YBT YBV YBW YBX",
  "YBY YCB YCC YCD YCG YCH YCK YCL YCM YCN YCO YCR YCS YCT YCU YCW YCY YDA YDB YDF YDL YDN YDP YDQ",
  "YDT YEC YEG YEI YEK YEL YEM YEN YEO YER YES YET YEU YEV YFA YFB YFC YFE YFH YFJ YFO YFR YFS YFX",
  "YGB YGG YGH YGJ YGK YGL YGM YGO YGP YGQ YGR YGT YGV YGW YGX YGZ YHA YHB YHD YHF YHI YHK YHM YHN",
  "YHO YHP YHR YHU YHY YHZ YIB YIC YIF YIH YIK YIN YIO YIP YIV YIW YJN YJT YKA YKF YKG YKL YKM YKN",
  "YKQ YKS YKU YKX YKY YKZ YLC YLD YLE YLH YLI YLJ YLK YLL YLT YLW YLY YMA YMG YMH YMJ YMM YMN YMO",
  "YMS YMT YMW YMX YNA YNB YNC YND YNE YNG YNJ YNL YNM YNO YNP YNS YNT YNY YNZ YOA YOC YOD YOG YOH",
  "YOJ YOL YOO YOP YOW YPA YPC YPD YPE YPG YPH YPJ YPL YPM YPN YPO YPQ YPR YPW YPX YPY YQA YQB YQC",
  "YQD YQF YQG YQH YQI YQK YQL YQM YQN YQQ YQR YQT YQU YQV YQW YQX YQY YQZ YRA YRB YRF YRG YRI YRJ",
  "YRL YRM YRQ YRS YRT YRV YSB YSC YSD YSF YSJ YSM YSO YSP YSR YST YSU YSY YTA YTE YTF YTH YTL YTM",
  "YTQ YTR YTS YTY YTZ YUB YUD YUE YUL YUM YUS YUT YUX YUY YVA YVB YVC YVG YVM YVO YVP YVQ YVR YVT",
  "YVV YVZ YWA YWB YWG YWH YWJ YWK YWL YWM YWP YWS YWY YXC YXD YXE YXH YXJ YXK YXL YXN YXP YXR YXS",
  "YXT YXU YXX YXY YXZ YYB YYC YYD YYE YYF YYG YYH YYJ YYL YYN YYQ YYR YYT YYU YYW YYY YYZ YZD YZE",
  "YZF YZG YZH YZP YZR YZS YZT YZU YZV YZW YZX YZY YZZ ZAC ZAD ZAG ZAH ZAJ ZAL ZAM ZAO ZAR ZAT ZAZ",
  "ZBF ZBM ZBR ZCL ZCN ZEC ZEM ZER ZFA ZFD ZFM ZFN ZGI ZGR ZGS ZGU ZHA ZHI ZHY ZIA ZIG ZIH ZIN ZJI",
  "ZJN ZKB ZKE ZKG ZKP ZLO ZLT ZMG ZMH ZMM ZMT ZNA ZND ZNE ZNF ZNZ ZOS ZPB ZPC ZPH ZQL ZQN ZQW ZRH",
  "ZRJ ZSA ZSE ZSJ ZSW ZTB ZTH ZTM ZTR ZTU ZUH ZUM ZVA ZVK ZWA ZWL ZYI ZYL ZZU"
].join(" ");
var AIRPORT_CODES = new Set(LIST.split(" "));

// src/importParser.ts
function parseFlightNumber(raw) {
  const s = raw.toUpperCase().replace(/[^A-Z0-9]/g, "");
  const m = /^([A-Z0-9]{2}[A-Z]?)([0-9]{1,4})[A-Z]?$/.exec(s);
  if (!m) return null;
  const chars = m[0];
  const airlineLen = chars.length >= 4 && /[A-Z]/.test(chars[2]) ? 3 : 2;
  const airline = chars.slice(0, airlineLen);
  if (!/[A-Z]/.test(airline)) return null;
  let num = chars.slice(airlineLen).replace(/[^0-9]/g, "");
  while (num.startsWith("0") && num.length > 1) num = num.slice(1);
  return { airline, number: num };
}
var IGNORE = /* @__PURE__ */ new Set([
  "THE",
  "AND",
  "FOR",
  "YOU",
  "ARE",
  "NOT",
  "PNR",
  "REF",
  "USD",
  "EUR",
  "GBP",
  "INR",
  "PM",
  "AM",
  "SEAT",
  "GATE",
  "VIA",
  "NEW",
  "TBA",
  "TBD",
  "ETA",
  "ETD",
  "UTC",
  "GMT"
]);
var NOT_CODES = /* @__PURE__ */ new Set(["NUMBER", "DETAIL", "STATUS", "PLEASE", "CHANGE", "MANAGE", "TICKET", "FLIGHT", "RECORD"]);
var MONTH = "jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?";
var MONTHS = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"];
function pad(n) {
  return n < 10 ? `0${n}` : `${n}`;
}
function daysIn(y, m) {
  return new Date(Date.UTC(y, m, 0)).getUTCDate();
}
function monthIndex(word) {
  return MONTHS.indexOf(word.slice(0, 3).toLowerCase()) + 1;
}
function inferYear(month, day, now) {
  const y = now.getUTCFullYear();
  const floor = now.getTime() - 60 * 864e5;
  for (const cand of [y - 1, y, y + 1]) {
    if (Date.UTC(cand, month - 1, day) >= floor) return cand;
  }
  return y + 1;
}
function make(y, m, d, now) {
  if (m < 1 || m > 12 || d < 1) return null;
  let year = y ?? inferYear(m, d, now);
  if (year < 100) year += 2e3;
  if (year < 1990 || year > 2100 || d > daysIn(year, m)) return null;
  return `${year}-${pad(m)}-${pad(d)}`;
}
function findDates(s, now, order = "DMY") {
  const out = [];
  const taken = [];
  const add2 = (index2, end, date) => {
    if (!date || taken.some(([a, b]) => index2 < b && end > a)) return;
    taken.push([index2, end]);
    out.push({ index: index2, end, date });
  };
  const rx = (src) => new RegExp(src, "gi");
  for (const m of s.matchAll(rx(String.raw`\b(\d{4})-(\d{1,2})-(\d{1,2})\b`))) {
    add2(m.index, m.index + m[0].length, make(+m[1], +m[2], +m[3], now));
  }
  for (const m of s.matchAll(rx(String.raw`\b(\d{1,2})(?:st|nd|rd|th)?[\s\-./]*(${MONTH})\b\.?(?:,?[\s\-./]*(\d{4}|\d{2})(?![:h]\d)\b)?`))) {
    add2(m.index, m.index + m[0].length, make(m[3] ? +m[3] : null, monthIndex(m[2]), +m[1], now));
  }
  for (const m of s.matchAll(rx(String.raw`\b(\d{1,2})(${MONTH})(\d{2})\b`))) {
    add2(m.index, m.index + m[0].length, make(+m[3], monthIndex(m[2]), +m[1], now));
  }
  for (const m of s.matchAll(rx(String.raw`\b(${MONTH})\.?\s+(\d{1,2})(?:st|nd|rd|th)?\b(?![:h]\d)(?:,?\s+(\d{4})\b)?`))) {
    add2(m.index, m.index + m[0].length, make(m[3] ? +m[3] : null, monthIndex(m[1]), +m[2], now));
  }
  for (const m of s.matchAll(rx(String.raw`\b(\d{1,2})[/.](\d{1,2})[/.](\d{4}|\d{2})\b`))) {
    const a = +m[1], b = +m[2];
    let day = order === "DMY" ? a : b, month = order === "DMY" ? b : a;
    if (month > 12 && day <= 12) [day, month] = [month, day];
    add2(m.index, m.index + m[0].length, make(+m[3], month, day, now));
  }
  return out.sort((x, y) => x.index - y.index);
}
function findTimes(s) {
  const out = [];
  const rx = /\b(\d{1,2})(?:[:h](\d{2}))?(?:\s*([ap])\.?m\b\.?)?/gi;
  for (const m of s.matchAll(rx)) {
    const hasMinutes = m[2] !== void 0, meridiem = m[3]?.toLowerCase();
    if (!hasMinutes && !meridiem) continue;
    let h = +m[1];
    const min = hasMinutes ? +m[2] : 0;
    if (min > 59) continue;
    if (meridiem) {
      if (h < 1 || h > 12) continue;
      if (meridiem === "p" && h < 12) h += 12;
      if (meridiem === "a" && h === 12) h = 0;
    } else if (h > 23) continue;
    out.push({ index: m.index, time: `${pad(h)}:${pad(min)}` });
  }
  return out;
}
function htmlToText(html) {
  return html.replace(/<(script|style|head)[\s\S]*?<\/\1>/gi, " ").replace(/<br\s*\/?>/gi, "\n").replace(/<\/(p|div|tr|li|h[1-6]|table|section)>/gi, "\n").replace(/<\/(td|th)>/gi, " ").replace(/<[^>]+>/g, " ").replace(/&nbsp;/gi, " ").replace(/&amp;/gi, "&").replace(/&lt;/gi, "<").replace(/&gt;/gi, ">").replace(/&quot;/gi, '"').replace(/&#39;|&apos;/gi, "'").replace(/&#(\d+);/g, (_, n) => String.fromCodePoint(Math.min(+n, 1114111))).replace(/[ \t\r\f\v]+/g, " ").replace(/\n\s*\n+/g, "\n");
}
function withoutDates(s, now, order) {
  let out = s;
  for (const d of findDates(s, now, order)) out = out.slice(0, d.index) + " ".repeat(d.end - d.index) + out.slice(d.end);
  return out;
}
function parseText(text, opts = {}) {
  const now = opts.now ?? /* @__PURE__ */ new Date();
  const order = opts.dateOrder ?? "DMY";
  const limit = opts.limit ?? 20;
  const lines = text.split(/\r\n|\r|\n/);
  const flightRx = /\b((?:[A-Z][0-9]|[0-9][A-Z]|[A-Z]{2})[A-Z]?)\s?-?\s?([0-9]{1,4})\b/g;
  const codeRx = /\b([A-Z]{3})\b/g;
  const seatRx = /seat[^0-9]{0,6}([0-9]{1,2}[A-K])\b/i;
  const pnrRx = /(?:confirmation|booking|record locator|pnr|reference)(?:\s+(?:number|code|no\.?|#))?[^A-Z0-9]{0,20}([A-Z0-9]{6})\b/gi;
  let pnr;
  for (const m of text.matchAll(pnrRx)) {
    const code = m[1];
    if (code === code.toUpperCase() && !NOT_CODES.has(code)) {
      pnr = code;
      break;
    }
  }
  const out = [];
  const seen = /* @__PURE__ */ new Set();
  let lastDate;
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    const lineDates = findDates(line, now, order);
    if (lineDates.length) lastDate = lineDates[0].date;
    for (const m of line.matchAll(flightRx)) {
      const parsed = parseFlightNumber(m[1] + m[2]);
      if (!parsed || IGNORE.has(parsed.airline)) continue;
      const start = m.index, end = start + m[0].length;
      if (lineDates.some((d) => start < d.end && end > d.index)) continue;
      if (pnr && m[0].replace(/[^A-Z0-9]/g, "") === pnr) continue;
      const window = lines.slice(Math.max(0, i - 2), Math.min(lines.length, i + 3)).join(" ");
      const unique = [];
      for (const scope of [line, window]) {
        for (const c2 of withoutDates(scope, now, order).matchAll(codeRx)) {
          const code = c2[1];
          if (!IGNORE.has(code) && AIRPORT_CODES.has(code) && !unique.includes(code)) unique.push(code);
        }
      }
      const hasContext = unique.length >= 2 || line.toLowerCase().includes("flight");
      if (!hasContext) continue;
      const windowDates = findDates(window, now, order);
      const date = windowDates[0]?.date ?? lastDate;
      const display = `${parsed.airline} ${parsed.number}`;
      const key = display + (date ?? "");
      if (seen.has(key)) continue;
      seen.add(key);
      const after = line.slice(m.index + m[0].length);
      const dateSpans = findDates(after, now, order);
      const times = findTimes(after).filter((t) => !dateSpans.some((d) => t.index >= d.index && t.index < d.end));
      const c = { number: display };
      if (date) c.date = date;
      if (times[0]) c.time = times[0].time;
      if (times[1]) c.arrivalTime = times[1].time;
      if (unique[0]) c.from = unique[0];
      if (unique[1]) c.to = unique[1];
      const seat = seatRx.exec(window)?.[1];
      if (seat) c.seat = seat.toUpperCase();
      if (pnr) c.bookingCode = pnr;
      out.push(c);
      if (out.length >= limit) return out;
    }
  }
  return out;
}

// src/schedule.ts
var MAX_WATCHES = 30;
function normaliseKey(raw) {
  if (typeof raw !== "string" || raw.length > 24) return null;
  const [num, day] = raw.split("|");
  if (!num || !day || !/^\d{4}-\d{2}-\d{2}$/.test(day)) return null;
  const p = parseFlightNumber(num);
  return p ? `${p.airline}${p.number}|${day}` : null;
}
function validateWatches(input, nowSec) {
  if (!Array.isArray(input) || input.length > MAX_WATCHES) return null;
  const out = [];
  const seen = /* @__PURE__ */ new Set();
  for (const w of input) {
    if (typeof w !== "object" || w === null) return null;
    const { key, dep, arr } = w;
    const k = normaliseKey(key);
    if (!k || typeof dep !== "number" || typeof arr !== "number" || !Number.isFinite(dep) || !Number.isFinite(arr)) return null;
    if (arr <= dep || arr - dep > 30 * 3600) return null;
    if (arr < nowSec - 6 * 3600 || dep > nowSec + 366 * 86400) continue;
    if (seen.has(k)) continue;
    seen.add(k);
    out.push({ key: k, dep: Math.floor(dep), arr: Math.floor(arr) });
  }
  return out;
}
function nextPoll(dep, arr, now, cfg) {
  if (now > arr + 2 * 3600) return null;
  const toDep = dep - now;
  let gap;
  if (toDep > 24 * 3600) gap = 12 * 3600;
  else if (toDep > 6 * 3600) gap = 3600;
  else if (toDep > 2 * 3600) gap = 30 * 60;
  else gap = Math.max(5, cfg.nearMinutes) * 60;
  const bands = [dep - 24 * 3600, dep - 6 * 3600, dep - 2 * 3600].filter((t) => t > now);
  const next = Math.min(now + gap, ...bands);
  return Math.min(next, arr + 2 * 3600);
}
function utcDay(nowSec) {
  return new Date(nowSec * 1e3).toISOString().slice(0, 10);
}
function statusSignature(json2) {
  const items = Array.isArray(json2) ? json2 : [json2];
  const pick = (e) => ({
    rev: e?.revisedTime?.utc ?? e?.revisedTime ?? null,
    pred: e?.predictedTime?.utc ?? null,
    rwy: e?.runwayTime?.utc ?? null,
    gate: e?.gate ?? null,
    term: e?.terminal ?? null,
    belt: e?.baggageBelt ?? null,
    apt: e?.airport?.iata ?? null
  });
  return JSON.stringify(
    items.map((it) => ({
      n: it?.number ?? null,
      s: it?.status ?? null,
      d: pick(it?.departure),
      a: pick(it?.arrival),
      reg: it?.aircraft?.reg ?? null
    }))
  );
}
function lookupPath(key) {
  const [num, day] = key.split("|");
  return `/flights/number/${encodeURIComponent(num)}/${day}`;
}

// src/moderation.ts
var MASKED = /* @__PURE__ */ new Set([
  "fuck",
  "fucker",
  "fucking",
  "fucked",
  "motherfucker",
  "shit",
  "shitty",
  "bullshit",
  "bitch",
  "bitches",
  "bastard",
  "asshole",
  "arsehole",
  "dick",
  "dickhead",
  "cunt",
  "twat",
  "wanker",
  "prick",
  "pussy",
  "slut",
  "whore",
  "crap",
  "piss",
  "pissed",
  "bollocks",
  "douche",
  "douchebag",
  "jackass",
  "dumbass"
]);
var BLOCKED = /* @__PURE__ */ new Set([
  "120f6e5b4ea32f65bda68452fcfaaef06b0136e1d0e4a6f60bc3771fa0936dd6",
  "08a841e996781e9e77d30a4e4420a8f501a280b00624e6d1224bf54aaff73eba",
  "8f5083e3e5c7dc8932f2bf58212f963f3a44752618c96297f82623f736c52738",
  "9915ba2d822280f22c283df4e76584a40e0119fc58f73c5f84d4fdb04d04fa6f",
  "158869a97379229b7681efae9d7f9c9214134e836d649ba53477c0c111414d59",
  "f9d0d9b18ae9033a5ea36df19bf279b059e887a9ae785db81117bceaecc95933",
  "98b52c4b6b7d1f48e7477a5ccc10955dd195d0ac5a38c8281bfeb08762634909",
  "c3de533e9b7fe63b79f648687a30d2861edd92fe7c3cd1f2c485e0a605367624",
  "16ea09fc78ca83ca502cbcf2377acdf280bf18f61e259153f0868405eedab5ef",
  "eef3bd091670c3447022d619c06ad15de96da72b5a66f28bb8b75d1b1c12a05f",
  "3b1e0d7c5dd45583867e897943e37a940a7e7321022317dd3deea01963ee365e",
  "e7b98c6aa5b944e0b315d350d423f895ac9e44fb84f1534b18c2572370a67b9e",
  "cc02032349c833ac5e97bac094560ed40e09acf34cb1978ab7a9840b9bf15b4d"
]);
var LEET = { "0": "o", "1": "i", "3": "e", "4": "a", "5": "s", "7": "t", "@": "a", "$": "s", "!": "i" };
function fold(word) {
  let out = "";
  for (const ch of word.normalize("NFKD").toLowerCase()) {
    if (/\p{M}/u.test(ch)) continue;
    out += LEET[ch] ?? ch;
  }
  return out.replace(/[^a-z]/g, "");
}
function squeeze(word) {
  return word.replace(/(.)\1{2,}/g, "$1");
}
function variants(folded) {
  return [.../* @__PURE__ */ new Set([folded, squeeze(folded), folded.replace(/(.)\1{2,}/g, "$1$1")])];
}
function words(text) {
  const out = [];
  const re = /[\p{L}\p{M}\p{N}@$!]+/gu;
  for (let m = re.exec(text); m; m = re.exec(text)) out.push({ start: m.index, end: m.index + m[0].length, raw: m[0] });
  return out;
}
function isMasked(folded) {
  return variants(folded).some((v) => MASKED.has(v));
}
async function isBlocked(folded) {
  if (!folded) return false;
  for (const v of variants(folded)) if (BLOCKED.has(await sha256Hex(v))) return true;
  return false;
}
var LINK = /(https?:\/\/|www\.|\b[a-z0-9-]+\.(com|net|org|io|ly|co|xyz|ru|cn|info|biz|me|app|link|shop|top)\b)/i;
async function checkText(text) {
  let out = "";
  let last = 0;
  let masked = 0;
  let blocked = false;
  for (const w of words(text)) {
    const f = fold(w.raw);
    if (await isBlocked(f)) blocked = true;
    if (isMasked(f)) {
      out += text.slice(last, w.start) + w.raw[0] + "*".repeat(Math.max(1, [...w.raw].length - 1));
      last = w.end;
      masked++;
    }
  }
  out += text.slice(last);
  return { text: out, blocked, masked, hasLink: LINK.test(text) };
}
function cleanText(raw, max, allowEmpty = false) {
  if (typeof raw !== "string") return allowEmpty && raw == null ? "" : null;
  const t = raw.normalize("NFC").replace(/\r\n?/g, "\n").replace(/[\u0000-\u0009\u000B-\u001F\u007F-\u009F\u200B-\u200F\u202A-\u202E\u2060-\u2069\uFEFF]/g, "").replace(/[ \t]+/g, " ").replace(/ *\n */g, "\n").replace(/\n{3,}/g, "\n\n").trim();
  if (!t && !allowEmpty) return null;
  if ([...t].length > max) return null;
  return t;
}
function reportThreshold(raw) {
  const n = Number(raw ?? "");
  return Number.isInteger(n) && n >= 1 && n <= 100 ? n : 3;
}

// src/photos.ts
var MAX_PHOTO_BYTES = 15e5;
var MAX_THUMB_BYTES = 3e5;
var MIN_PHOTO_SIDE = 16;
var MAX_PHOTO_SIDE = 4096;
var MAX_PHOTO_PIXELS = 4096 * 3072;
var UPLOAD_TTL = 15 * 60;
var READ_TTL = 6 * 3600;
var PHOTO_EDGE_SECONDS = 600;
var PHOTO_TYPES = ["image/jpeg", "image/webp"];
function newId() {
  const b = crypto.getRandomValues(new Uint8Array(16));
  return btoa(String.fromCharCode(...b)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}
var ID = /^[A-Za-z0-9_-]{22}$/;
async function hmac(secret, message) {
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return toHex(await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(message)));
}
function sameHex(a, b) {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}
async function signUpload(secret, photoId, owner, exp) {
  return hmac(secret, `up:${photoId}:${owner}:${exp}`);
}
async function signRead(secret, photoId, variant, exp) {
  return hmac(secret, `ph:${photoId}:${variant}:${exp}`);
}
async function readPath(secret, photoId, variant, now) {
  const exp = (Math.floor(now / READ_TTL) + 2) * READ_TTL;
  return `/ph/${photoId}/${variant}?exp=${exp}&sig=${await signRead(secret, photoId, variant, exp)}`;
}
function looksLike(type, b) {
  if (type === "image/jpeg") return b.length > 3 && b[0] === 255 && b[1] === 216 && b[2] === 255;
  if (type === "image/png") return b.length > 8 && b[0] === 137 && b[1] === 80 && b[2] === 78 && b[3] === 71;
  if (type === "image/webp") {
    return b.length > 12 && b[0] === 82 && b[1] === 73 && b[2] === 70 && b[3] === 70 && b[8] === 87 && b[9] === 69 && b[10] === 66 && b[11] === 80;
  }
  return false;
}
function storageKind(env) {
  return env.PHOTOS ? "r2" : "d1";
}
function r2Key(photoId, variant) {
  return `feed/${photoId}/${variant}`;
}
async function putBytes(env, storage, photoId, variant, type, bytes) {
  if (storage === "r2" && env.PHOTOS) {
    await env.PHOTOS.put(r2Key(photoId, variant), bytes, { httpMetadata: { contentType: type } });
    return;
  }
  await env.DB.prepare("INSERT INTO photo_blobs (photo_id, variant, data) VALUES (?1, ?2, ?3) ON CONFLICT (photo_id, variant) DO UPDATE SET data = excluded.data").bind(photoId, variant, bytes).run();
}
async function getBytes(env, storage, photoId, variant) {
  if (storage === "r2" && env.PHOTOS) {
    const obj = await env.PHOTOS.get(r2Key(photoId, variant));
    return obj ? new Uint8Array(await obj.arrayBuffer()) : null;
  }
  const row = await env.DB.prepare("SELECT data FROM photo_blobs WHERE photo_id = ?1 AND variant = ?2").bind(photoId, variant).first();
  if (!row) return null;
  return row.data instanceof ArrayBuffer ? new Uint8Array(row.data) : new Uint8Array(row.data);
}
async function forgetCachedPhoto(origin, photoId) {
  if (typeof caches === "undefined") return;
  await Promise.all(["full", "thumb"].map((v) => caches.default.delete(new Request(`${origin}/ph-cache/${photoId}/${v}`)).catch(() => false)));
}
async function deletePhoto(env, photoId) {
  const row = await env.DB.prepare("SELECT storage FROM photos WHERE photo_id = ?1").bind(photoId).first();
  await deletePhotos(env, row ? [{ photo_id: photoId, storage: row.storage }] : []);
}
async function deletePhotos(env, photos) {
  if (photos.length === 0) return;
  const inR2 = photos.filter((p) => p.storage === "r2").flatMap((p) => [r2Key(p.photo_id, "full"), r2Key(p.photo_id, "thumb")]);
  if (env.PHOTOS) for (let i = 0; i < inR2.length; i += 1e3) await env.PHOTOS.delete(inR2.slice(i, i + 1e3));
  const ids = JSON.stringify(photos.map((p) => p.photo_id));
  await env.DB.batch([
    env.DB.prepare("DELETE FROM photo_blobs WHERE photo_id IN (SELECT value FROM json_each(?1))").bind(ids),
    env.DB.prepare("DELETE FROM photos WHERE photo_id IN (SELECT value FROM json_each(?1))").bind(ids),
    env.DB.prepare("DELETE FROM jobs WHERE target IN (SELECT value FROM json_each(?1))").bind(ids)
  ]);
}

// src/jobs.ts
var JOB_KINDS = ["thumbnail", "moderate"];
var LEASE_SECONDS = 300;
var MAX_ATTEMPTS = 5;
var JOB_MAX_AGE = 3 * 86400;
async function enqueue(env, kind, target, now) {
  if (!env.JOBS_TOKEN) return;
  await env.DB.prepare("INSERT INTO jobs (job_id, kind, target, status, created_at) VALUES (?1, ?2, ?3, 'queued', ?4)").bind(newId(), kind, target, now).run();
}
var CHECK_REPORTER = "check";
var CHECK_PREFIX = { post: { full: "", thumb: "thumb:" }, profile: { full: "profile:", thumb: "profile-thumb:" } };
function checkJobTarget(t) {
  return CHECK_PREFIX[t.kind][t.variant] + t.id;
}
function checkTarget(target) {
  for (const kind of ["profile", "post"]) {
    for (const variant of ["thumb", "full"]) {
      const prefix = CHECK_PREFIX[kind][variant];
      if (prefix && target.startsWith(prefix)) return { kind, id: target.slice(prefix.length), variant };
    }
  }
  return { kind: "post", id: target, variant: "full" };
}
async function enqueuePostChecks(env, postId, hasThumb, now) {
  await enqueue(env, "moderate", postId, now);
  if (hasThumb) await enqueue(env, "moderate", checkJobTarget({ kind: "post", id: postId, variant: "thumb" }), now);
}
async function enqueueProfileChecks(env, accountId, hasThumb, now) {
  await enqueue(env, "moderate", checkJobTarget({ kind: "profile", id: accountId, variant: "full" }), now);
  if (hasThumb) await enqueue(env, "moderate", checkJobTarget({ kind: "profile", id: accountId, variant: "thumb" }), now);
}
function profileJobTargets(accountId) {
  return ["full", "thumb"].map((variant) => checkJobTarget({ kind: "profile", id: accountId, variant }));
}
function holdAvatarStatement(env, accountId) {
  return env.DB.prepare(
    "UPDATE photos SET status = 'held' WHERE photo_id = (SELECT avatar_photo_id FROM profiles WHERE account_id = ?1) AND status = 'attached' RETURNING photo_id"
  ).bind(accountId);
}
async function checkPhoto(env, t) {
  const row = t.kind === "post" ? await env.DB.prepare("SELECT photo_id FROM posts WHERE post_id = ?1").bind(t.id).first() : await env.DB.prepare("SELECT avatar_photo_id AS photo_id FROM profiles WHERE account_id = ?1").bind(t.id).first();
  return row?.photo_id ? { photoId: row.photo_id, variant: t.variant } : null;
}
async function leased(env, jobId, kind, now) {
  const row = await env.DB.prepare("SELECT job_id, kind, target, attempts FROM jobs WHERE job_id = ?1 AND status = 'leased' AND lease_until >= ?2").bind(jobId, now).first();
  if (!row || kind !== null && row.kind !== kind) throw new HttpError(404, "job_not_found");
  return row;
}
async function finish(env, jobId, result) {
  await env.DB.prepare("UPDATE jobs SET status = 'done', result = ?2 WHERE job_id = ?1").bind(jobId, JSON.stringify(result)).run();
}
async function handleJobs(req, env, url, now) {
  const path = url.pathname.slice("/v1/jobs".length);
  const m = req.method;
  let r;
  if (path === "/claim" && m === "POST") {
    const body = await readJSON(req, 4096);
    const kinds = Array.isArray(body.kinds) ? body.kinds.filter((k) => JOB_KINDS.includes(k)) : [...JOB_KINDS];
    if (kinds.length === 0) throw new HttpError(400, "bad_kinds");
    const max = typeof body.max === "number" && Number.isInteger(body.max) ? Math.min(10, Math.max(1, body.max)) : 5;
    const rows = await env.DB.prepare(
      `UPDATE jobs SET status = 'leased', lease_until = ?, attempts = attempts + 1
       WHERE job_id IN (
         SELECT job_id FROM jobs
         WHERE (status = 'queued' OR (status = 'leased' AND lease_until < ?)) AND attempts < ? AND created_at >= ?
           AND kind IN (${kinds.map(() => "?").join(", ")})
         ORDER BY created_at LIMIT ?)
       RETURNING job_id, kind, target, attempts`
    ).bind(now + LEASE_SECONDS, now, MAX_ATTEMPTS, now - JOB_MAX_AGE, ...kinds, max).all();
    const jobs = [];
    for (const j of rows.results) jobs.push({ id: j.job_id, kind: j.kind, attempt: j.attempts, leaseUntil: (now + LEASE_SECONDS) * 1e3, input: await jobInput(env, j) });
    return json({ jobs });
  }
  if ((r = /^\/([^/]+)\/photo$/.exec(path)) && m === "GET") {
    const job = await leased(env, r[1], null, now);
    const pick = job.kind === "thumbnail" ? { photoId: job.target, variant: "full" } : await checkPhoto(env, checkTarget(job.target));
    const p = pick ? await env.DB.prepare("SELECT content_type, storage, has_thumb FROM photos WHERE photo_id = ?1 AND status <> 'pending'").bind(pick.photoId).first() : null;
    const usable = p && pick && (pick.variant === "full" || p.has_thumb);
    const bytes = usable ? await getBytes(env, p.storage, pick.photoId, pick.variant) : null;
    if (!p || !pick || !bytes) throw new HttpError(404, "photo_gone");
    const type = pick.variant === "thumb" ? "image/jpeg" : p.content_type;
    return new Response(bytes, { headers: { "content-type": type, "cache-control": "no-store" } });
  }
  if ((r = /^\/([^/]+)\/thumb$/.exec(path)) && m === "PUT") {
    const job = await leased(env, r[1], "thumbnail", now);
    if ((req.headers.get("content-type") ?? "").toLowerCase().split(";")[0].trim() !== "image/jpeg") throw new HttpError(415, "jpeg_only");
    const bytes = await readBody(req, MAX_THUMB_BYTES);
    if (!looksLike("image/jpeg", bytes)) throw new HttpError(400, "not_an_image");
    const p = await env.DB.prepare("SELECT storage FROM photos WHERE photo_id = ?1").bind(job.target).first();
    if (!p) {
      await finish(env, job.job_id, { skipped: "photo_gone" });
      return json({ done: true });
    }
    await putBytes(env, p.storage, job.target, "thumb", "image/jpeg", bytes);
    await env.DB.prepare("UPDATE photos SET has_thumb = 1 WHERE photo_id = ?1").bind(job.target).run();
    await finish(env, job.job_id, { bytes: bytes.byteLength });
    return json({ done: true });
  }
  if ((r = /^\/([^/]+)\/result$/.exec(path)) && m === "POST") {
    const job = await leased(env, r[1], "moderate", now);
    const body = await readJSON(req, 4096);
    const verdict = body.verdict;
    if (verdict !== "ok" && verdict !== "flag") throw new HttpError(400, "bad_verdict");
    const labels = Array.isArray(body.labels) ? body.labels.filter((l) => typeof l === "string" && /^[a-z0-9_-]{1,32}$/.test(l)).slice(0, 10) : [];
    if (verdict === "flag") {
      const t = checkTarget(job.target);
      if (t.kind === "post") {
        await env.DB.prepare("UPDATE posts SET status = 'held', held_reason = 'check' WHERE post_id = ?1 AND status = 'visible'").bind(t.id).run();
      } else {
        const note = `check${t.variant === "thumb" ? " (thumbnail)" : ""}: ${labels.join(", ") || "flagged"}`.slice(0, 200);
        const [held] = await env.DB.batch([
          holdAvatarStatement(env, t.id),
          // One open report from the check per account; a new flag after a moderator's review opens it again.
          env.DB.prepare(
            `INSERT INTO reports (kind, target, reporter, reason, note, created_at) SELECT 'account', ?1, ?2, 'other', ?3, ?4
             WHERE EXISTS (SELECT 1 FROM accounts WHERE account_id = ?1)
             ON CONFLICT (kind, target, reporter) DO UPDATE SET resolved = 0, note = excluded.note, created_at = excluded.created_at`
          ).bind(t.id, CHECK_REPORTER, note, Date.now())
        ]);
        for (const h of held.results) await forgetCachedPhoto(url.origin, h.photo_id);
      }
    }
    await finish(env, job.job_id, { verdict, labels });
    return json({ done: true });
  }
  if ((r = /^\/([^/]+)\/fail$/.exec(path)) && m === "POST") {
    const row = await env.DB.prepare("SELECT attempts FROM jobs WHERE job_id = ?1 AND status = 'leased'").bind(r[1]).first();
    if (!row) throw new HttpError(404, "job_not_found");
    const giveUp = row.attempts >= MAX_ATTEMPTS;
    await env.DB.prepare("UPDATE jobs SET status = ?2, lease_until = 0 WHERE job_id = ?1").bind(r[1], giveUp ? "failed" : "queued").run();
    return json({ requeued: !giveUp });
  }
  if (path === "/stats" && m === "GET") {
    const rows = await env.DB.prepare("SELECT kind, status, COUNT(*) AS n FROM jobs GROUP BY kind, status").all();
    return json({ jobs: rows.results });
  }
  throw new HttpError(404, "not_found");
}
async function jobInput(env, j) {
  if (j.kind === "thumbnail") {
    const p = await env.DB.prepare("SELECT content_type, width, height FROM photos WHERE photo_id = ?1").bind(j.target).first();
    return { photoId: j.target, contentType: p?.content_type ?? null, width: p?.width ?? null, height: p?.height ?? null };
  }
  const t = checkTarget(j.target);
  if (t.kind === "profile") {
    const pr = await env.DB.prepare("SELECT p.bio, p.avatar_photo_id, ph.has_thumb FROM profiles p LEFT JOIN photos ph ON ph.photo_id = p.avatar_photo_id WHERE p.account_id = ?1").bind(t.id).first();
    const hasPhoto = Boolean(pr?.avatar_photo_id) && (t.variant === "full" || Boolean(pr?.has_thumb));
    return { accountId: t.id, check: t.variant === "thumb" ? "avatar_thumbnail" : "profile", caption: t.variant === "full" ? pr?.bio ?? null : null, hasPhoto, flight: null };
  }
  const post = await env.DB.prepare("SELECT p.caption, p.photo_id, p.dep, p.arr, p.flight_number, ph.has_thumb FROM posts p LEFT JOIN photos ph ON ph.photo_id = p.photo_id WHERE p.post_id = ?1").bind(t.id).first();
  if (t.variant === "thumb") {
    return { postId: t.id, check: "thumbnail", caption: null, hasPhoto: Boolean(post?.photo_id && post.has_thumb), flight: null };
  }
  return { postId: t.id, caption: post?.caption ?? null, hasPhoto: Boolean(post?.photo_id), flight: post?.flight_number ? `${post.flight_number} ${post.dep}-${post.arr}` : null };
}

// src/media.ts
var MAX_CLIENT_THUMB_BYTES = 25e4;
var MAX_CLIENT_THUMB_SIDE = 1080;
var THUMB_OPEN_STATUSES = ["pending", "uploaded"];
var THUMB_ASPECT_TOLERANCE = 0.03;
var MAX_PHOTO_ASPECT = 8;
function photoShapeProblem(width, height) {
  if (width <= 0 || height <= 0) return "bad_dimensions";
  return Math.max(width, height) / Math.min(width, height) > MAX_PHOTO_ASPECT ? "odd_shape" : null;
}
function declaredSizeProblem(type, bytes, declared) {
  if (type !== "image/jpeg") return null;
  const size = jpegSize(bytes);
  if (!size) return null;
  const same = size.width === declared.width && size.height === declared.height;
  const turned = size.width === declared.height && size.height === declared.width;
  return same || turned ? null : "dimensions_mismatch";
}
function photoETag(photoId, variant) {
  return `"${photoId}.${variant}"`;
}
function etagMatches(req, etag) {
  const header = req.headers.get("if-none-match");
  if (!header) return false;
  return header.split(",").some((part) => {
    const t = part.trim();
    return t === "*" || t === etag || t === `W/${etag}`;
  });
}
function photoTint(raw) {
  if (typeof raw !== "string" || !/^#[0-9a-fA-F]{6}$/.test(raw)) return null;
  return raw.toLowerCase();
}
function jpegSize(b) {
  if (b.length < 4 || b[0] !== 255 || b[1] !== 216) return null;
  let i = 2;
  while (i + 3 < b.length) {
    if (b[i] !== 255) return null;
    const marker = b[i + 1];
    if (marker === 255) {
      i += 1;
      continue;
    }
    if (marker === 1 || marker >= 208 && marker <= 215) {
      i += 2;
      continue;
    }
    if (marker === 218 || marker === 217) return null;
    const length = b[i + 2] << 8 | b[i + 3];
    if (length < 2) return null;
    const isFrame = marker >= 192 && marker <= 207 && marker !== 196 && marker !== 200 && marker !== 204;
    if (isFrame) {
      if (i + 8 >= b.length || length < 7) return null;
      const height = b[i + 5] << 8 | b[i + 6];
      const width = b[i + 7] << 8 | b[i + 8];
      return width > 0 && height > 0 ? { width, height } : null;
    }
    i += 2 + length;
  }
  return null;
}
function thumbProblem(thumb, photo) {
  const long = Math.max(thumb.width, thumb.height);
  if (Math.min(thumb.width, thumb.height) < MIN_PHOTO_SIDE || long > MAX_CLIENT_THUMB_SIDE) return "bad_dimensions";
  if (thumb.width > photo.width || thumb.height > photo.height) return "bad_dimensions";
  const a = thumb.width / thumb.height;
  const b = photo.width / photo.height;
  const slack = THUMB_ASPECT_TOLERANCE + 1 / Math.min(thumb.width, thumb.height);
  if (Math.abs(a - b) / b > slack) return "wrong_shape";
  return null;
}
function precheckThumb(req) {
  const declared = req.headers.get("content-length");
  if (declared !== null && (!/^\d+$/.test(declared) || Number(declared) > MAX_CLIENT_THUMB_BYTES)) throw new HttpError(413, "too_large");
  const type = (req.headers.get("content-type") ?? "").toLowerCase().split(";")[0].trim();
  if (type !== "image/jpeg") throw new HttpError(415, "wrong_type");
}
function thumbUploadURL(origin, photoId, exp, sig) {
  return `${origin}/v1/social/uploads/${photoId}/thumb?exp=${exp}&sig=${sig}`;
}
async function putClientThumb(req, env, secret, url, id, account, now) {
  precheckThumb(req);
  if (!ID.test(id)) throw new HttpError(404, "not_found");
  const exp = Number(url.searchParams.get("exp") ?? "");
  const sig = url.searchParams.get("sig") ?? "";
  if (!Number.isInteger(exp) || exp < now || !/^[0-9a-f]{64}$/.test(sig)) throw new HttpError(403, "bad_signature");
  const a = await account();
  if (!sameHex(sig, await signUpload(secret, id, a.account_id, exp))) throw new HttpError(403, "bad_signature");
  const row = await env.DB.prepare("SELECT owner, status, storage, has_thumb, width, height FROM photos WHERE photo_id = ?1").bind(id).first();
  if (!row || row.owner !== a.account_id) throw new HttpError(404, "not_found");
  if (row.has_thumb) throw new HttpError(409, "already_uploaded");
  if (!THUMB_OPEN_STATUSES.includes(row.status)) throw new HttpError(409, "photo_attached");
  const bytes = await readBody(req, MAX_CLIENT_THUMB_BYTES);
  if (!looksLike("image/jpeg", bytes)) throw new HttpError(400, "not_an_image");
  const size = jpegSize(bytes);
  if (!size) throw new HttpError(400, "not_an_image");
  const problem = thumbProblem(size, row);
  if (problem) throw new HttpError(400, problem);
  const [claimed] = await env.DB.batch([
    env.DB.prepare(
      `UPDATE photos SET has_thumb = 1 WHERE photo_id = ?1 AND has_thumb = 0 AND status IN (${THUMB_OPEN_STATUSES.map((x) => `'${x}'`).join(", ")})
       RETURNING 1 AS ok`
    ).bind(id),
    // The helper has nothing left to do for this photo. A job it holds right now finds itself gone and moves on.
    env.DB.prepare(
      `UPDATE jobs SET status = 'done', result = '{"skipped":"client_thumb"}'
       WHERE target = ?1 AND kind = 'thumbnail' AND status IN ('queued', 'leased') AND changes() = 1`
    ).bind(id)
  ]);
  if (claimed.results.length === 0) throw new HttpError(409, "photo_attached");
  try {
    await putBytes(env, row.storage, id, "thumb", "image/jpeg", bytes);
  } catch (e) {
    await env.DB.prepare("UPDATE photos SET has_thumb = 0 WHERE photo_id = ?1").bind(id).run().catch(() => void 0);
    throw e;
  }
  return json({ photoId: id, thumbBytes: bytes.byteLength, width: size.width, height: size.height });
}

// src/ranking.ts
var DEFAULT_CANDIDATES = 200;
var SNAPSHOT_SECONDS = 300;
var OWN_POSTS_READ = 50;
var LIKES_READ = 100;
var TAIL_ROUNDS = 3;
var AUTHOR_WINDOW = 10;
var AUTHOR_PER_WINDOW = 3;
var TRENDING_POSTS_READ = 2e3;
var TRENDING_TOP = 8;
var TRENDING_HOURS = 24;
var TRENDING_SLOTS = [1, 4];
var TRENDING_MIN_AGE_SECONDS = 20 * 60;
var TRENDING_STALE_SECONDS = 45 * 60;
var TRENDING_CACHE_SECONDS = 300;
var DECADE_MS = 45e6;
var WEIGHTS = {
  /** You follow the author. */
  follow: 0.9,
  /** Per recent like of yours on the author's posts, up to likedAuthorMax. */
  likedAuthor: 0.15,
  likedAuthorMax: 0.45,
  /** A route you posted (full) or liked (half), either direction. */
  route: 0.5,
  /** One end of the route is an airport you posted (full) or liked (half), when the route itself didn't match. */
  airport: 0.2,
  /** The same aircraft family as one you posted (full) or liked (half): 787, A350, E190 … */
  aircraft: 0.25,
  /** Up to this much for a brand-new post, falling to nothing at freshHours. */
  fresh: 0.3,
  freshHours: 3,
  /** Taken off an author's second, third … post in the candidate set (in hot order), per post before it. */
  authorFatigue: 0.4,
  /** The same for a route's posts. */
  routeFatigue: 0.15
};
var ENGAGEMENT_KNOTS = [
  [0, 0, 0.30103],
  [1, 0.30103, 0.30103],
  [3, 0.60206, 0.39794],
  [9, 1, 0.47712],
  [29, 1.47712, 0.52288],
  [99, 2, 0.47712],
  [299, 2.47712, 0.52288],
  [999, 3, 0.47712],
  [2999, 3.47712, 0.52288],
  [9999, 4, 0.47712],
  [29999, 4.47712, 0.52288],
  [99999, 5, 0]
];
function engagementScore(likes, comments) {
  const x = likes + 2 * comments;
  if (x <= 0) return 0;
  for (let i = 1; i < ENGAGEMENT_KNOTS.length; i++) {
    const [x1] = ENGAGEMENT_KNOTS[i];
    if (x <= x1) {
      const [x0, y0, dy] = ENGAGEMENT_KNOTS[i - 1];
      return y0 + (x - x0) * dy / (x1 - x0);
    }
  }
  return 5;
}
var NO_AFFINITY = { follows: /* @__PURE__ */ new Set(), likedAuthors: /* @__PURE__ */ new Map(), routes: /* @__PURE__ */ new Map(), airports: /* @__PURE__ */ new Map(), aircraft: /* @__PURE__ */ new Map() };
function routeKey(dep, arr) {
  if (!dep || !arr) return null;
  return dep < arr ? `${dep}-${arr}` : `${arr}-${dep}`;
}
function aircraftFamily(raw) {
  if (!raw) return null;
  const words2 = raw.toUpperCase().split(/[\s/-]+/).filter((w) => w.length > 0);
  for (let i = 0; i < words2.length; i++) {
    const m = /^([A-Z]*\d+)/.exec(words2[i]);
    if (!m) continue;
    const b7 = /^B(7\d7)$/.exec(m[1]);
    if (b7) return b7[1];
    if (/^\d+$/.test(m[1]) && !/^7\d7$/.test(m[1]) && i > 0 && /^[A-Z]{2,8}$/.test(words2[i - 1]) && words2[i - 1] !== "BOEING" && words2[i - 1] !== "AIRBUS") {
      return (words2[i - 1] + m[1]).slice(0, 12);
    }
    return m[1].slice(0, 12);
  }
  return null;
}
function byScore(a, b) {
  return b.score - a.score || (a.c.id < b.c.id ? 1 : a.c.id > b.c.id ? -1 : 0);
}
function affinityScore(c, a) {
  let s = 0;
  if (a.follows.has(c.author)) s += WEIGHTS.follow;
  const liked = a.likedAuthors.get(c.author) ?? 0;
  if (liked > 0) s += Math.min(WEIGHTS.likedAuthorMax, WEIGHTS.likedAuthor * liked);
  const route = routeKey(c.dep, c.arr);
  const routeWeight = route ? a.routes.get(route) ?? 0 : 0;
  if (routeWeight > 0) s += WEIGHTS.route * routeWeight;
  else {
    const airport = Math.max(c.dep ? a.airports.get(c.dep) ?? 0 : 0, c.arr ? a.airports.get(c.arr) ?? 0 : 0);
    s += WEIGHTS.airport * airport;
  }
  const family = aircraftFamily(c.aircraft);
  if (family) s += WEIGHTS.aircraft * (a.aircraft.get(family) ?? 0);
  return s;
}
function rankCandidates(cands, a, now) {
  const hot = cands.map((c) => ({ c, score: engagementScore(c.likes, c.comments) - (now - c.createdAt) / DECADE_MS }));
  hot.sort(byScore);
  const authorSeen = /* @__PURE__ */ new Map();
  const routeSeen = /* @__PURE__ */ new Map();
  const out = [];
  for (const h of hot) {
    const c = h.c;
    const ageHours = Math.max(0, (now - c.createdAt) / 36e5);
    const fresh = WEIGHTS.fresh * Math.max(0, 1 - ageHours / WEIGHTS.freshHours);
    const k = authorSeen.get(c.author) ?? 0;
    authorSeen.set(c.author, k + 1);
    const route = routeKey(c.dep, c.arr);
    const r = route ? routeSeen.get(route) ?? 0 : 0;
    if (route) routeSeen.set(route, r + 1);
    const score = h.score + affinityScore(c, a) + fresh - WEIGHTS.authorFatigue * k - WEIGHTS.routeFatigue * r;
    out.push({ c, score });
  }
  return out.sort(byScore);
}
function arrange(ranked) {
  const pool = [...ranked];
  const out = [];
  while (pool.length) {
    const prev = out[out.length - 1];
    const prev2 = out[out.length - 2];
    const recent = out.slice(-(AUTHOR_WINDOW - 1));
    const prevRoute = prev ? routeKey(prev.c.dep, prev.c.arr) : null;
    const noTriple = (s) => !(prev && prev2 && prev.c.author === s.c.author && prev2.c.author === s.c.author);
    const notCrowded = (s) => recent.filter((x) => x.c.author === s.c.author).length < AUTHOR_PER_WINDOW;
    const newRoute = (s) => {
      const r = routeKey(s.c.dep, s.c.arr);
      return !r || r !== prevRoute;
    };
    let i = pool.findIndex((s) => noTriple(s) && notCrowded(s) && newRoute(s));
    if (i < 0) i = pool.findIndex((s) => noTriple(s) && notCrowded(s));
    if (i < 0) i = pool.findIndex(noTriple);
    if (i < 0) i = 0;
    out.push(pool.splice(i, 1)[0]);
  }
  return out;
}
function pageAfter(arranged, cursor, n) {
  let rest = arranged;
  if (cursor) {
    const at = arranged.findIndex((s) => s.c.id === cursor.id);
    rest = at >= 0 ? arranged.slice(at + 1) : arranged.filter((s) => s.score < cursor.score || s.score === cursor.score && s.c.id < cursor.id);
  }
  return { posts: rest.slice(0, n), more: rest.length > n };
}
function parseTopic(q) {
  const airport = q.get("airport");
  const aircraft = q.get("aircraft");
  if (airport !== null && aircraft !== null) throw new HttpError(400, "bad_topic");
  if (airport !== null) {
    const key = airport.trim().toUpperCase();
    if (!/^[A-Z]{3}$/.test(key)) throw new HttpError(400, "bad_topic");
    return { kind: "airport", key };
  }
  if (aircraft !== null) {
    const key = aircraft.trim().toUpperCase();
    if (!/^[A-Z0-9]{1,12}$/.test(key)) throw new HttpError(400, "bad_topic");
    return { kind: "aircraft", key };
  }
  return null;
}
function matchesTopic(c, t) {
  if (!t) return true;
  if (t.kind === "airport") return c.dep === t.key || c.arr === t.key;
  return aircraftFamily(c.aircraft) === t.key;
}
function b64url(s) {
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}
function encodeCursor(c) {
  const o = c.mode === "c" ? { v: 2, m: "c", s: c.at, b: c.bucket, sc: c.score, id: c.id } : { v: 2, m: "h", hs: c.hot, id: c.id };
  return b64url(JSON.stringify(o));
}
function decodeCursor(raw) {
  if (!raw || raw.length > 300 || !/^[A-Za-z0-9_-]+$/.test(raw)) return null;
  let o;
  try {
    const padded = raw.replace(/-/g, "+").replace(/_/g, "/") + "===".slice((raw.length + 3) % 4);
    o = JSON.parse(atob(padded));
  } catch {
    return null;
  }
  if (!o || typeof o !== "object" || o.v !== 2 || typeof o.id !== "string" || !ID.test(o.id)) return null;
  if (o.m === "c") {
    const { s, b, sc } = o;
    if (typeof s !== "number" || !Number.isInteger(s) || s < 0 || s > 1e15) return null;
    if (typeof b !== "number" || !Number.isInteger(b) || b < 0) return null;
    if (typeof sc !== "number" || !Number.isFinite(sc)) return null;
    return { mode: "c", at: s, bucket: b, score: sc, id: o.id };
  }
  if (o.m === "h") {
    if (typeof o.hs !== "number" || !Number.isFinite(o.hs)) return null;
    return { mode: "h", hot: o.hs, id: o.id };
  }
  return null;
}
function setting(env, name) {
  const v = env[name];
  return typeof v === "string" ? v.trim() : void 0;
}
function forYouCacheSeconds(env) {
  const raw = setting(env, "FORYOU_CACHE_SECONDS");
  if (!raw) return setting(env, "FEED_CACHE_SECONDS") === "0" ? 0 : 60;
  const n = Number(raw);
  return Number.isInteger(n) && n >= 0 ? Math.min(n, 300) : 60;
}
function candidateCount(env) {
  const n = Number(setting(env, "FORYOU_CANDIDATES") ?? "");
  return Number.isInteger(n) && n > 0 ? Math.min(500, Math.max(50, n)) : DEFAULT_CANDIDATES;
}
async function handleRanking(env, url, path, method, keyId, ctx) {
  if (path === "/posts" && method === "GET" && url.searchParams.get("scope") === "foryou") {
    return forYou(env, env.FEED_SECRET, url, await viewerId(env, keyId), ctx);
  }
  if (path === "/trending") {
    if (method !== "GET") throw new HttpError(405, "method_not_allowed");
    return trending(env, url, ctx);
  }
  return null;
}
function rankedSelect() {
  return postSelect(false).replace(/^SELECT /, "SELECT p.hot_score, a.status AS author_status, ");
}
function candidateQuery(n) {
  return {
    text: `${rankedSelect()} WHERE p.rowid IN (SELECT q.rowid FROM posts q WHERE q.status = 'visible' ORDER BY q.hot_score DESC, q.post_id DESC LIMIT ?)`,
    params: [n]
  };
}
function tailQuery(hot, id, n) {
  return {
    text: `${rankedSelect()} WHERE p.rowid IN (SELECT q.rowid FROM posts q WHERE q.status = 'visible' AND (q.hot_score, q.post_id) < (?, ?)
      ORDER BY q.hot_score DESC, q.post_id DESC LIMIT ?)`,
    params: [hot, id, n]
  };
}
function toCandidate(r) {
  return { id: r.post_id, author: r.author, createdAt: r.created_at, likes: r.like_count, comments: r.comment_count, dep: r.dep, arr: r.arr, aircraft: r.aircraft };
}
function lowest(rows) {
  let low = null;
  for (const r of rows) {
    if (!low || r.hot_score < low.hot_score || r.hot_score === low.hot_score && r.post_id < low.post_id) low = r;
  }
  return low;
}
async function candidates(env, url, bucket, ttl, ctx) {
  const n = candidateCount(env);
  const cache = ttl > 0 ? edgeCache() : null;
  const key = new Request(`${url.origin}/feed-cache/v2/foryou?b=${bucket}&s=${ttl}&n=${n}`);
  const hit = cache ? await cache.match(key) : void 0;
  if (hit) {
    const rows = await hit.json();
    return { rows, full: rows.length >= n, state: "hit" };
  }
  const q = candidateQuery(n);
  const res = await env.DB.prepare(q.text).bind(...q.params).all();
  if (cache) {
    const keep = Math.max(ttl, SNAPSHOT_SECONDS) + ttl;
    const copy = new Response(JSON.stringify(res.results), { headers: { "content-type": "application/json", "cache-control": `public, max-age=${keep}` } });
    await later(ctx, cache.put(key, copy));
  }
  return { rows: res.results, full: res.results.length >= n, state: cache ? "miss" : "off" };
}
async function readerData(env, viewer) {
  const [blocks, follows, own, likes] = await env.DB.batch([
    env.DB.prepare("SELECT blocked AS id FROM blocks WHERE blocker = ?1 UNION SELECT blocker FROM blocks WHERE blocked = ?1").bind(viewer),
    env.DB.prepare("SELECT followee AS id FROM follows WHERE follower = ?1 LIMIT ?2").bind(viewer, MAX_FOLLOWS),
    env.DB.prepare("SELECT dep, arr, aircraft FROM posts WHERE author = ?1 AND status = 'visible' ORDER BY created_at DESC, post_id DESC LIMIT ?2").bind(
      viewer,
      OWN_POSTS_READ
    ),
    env.DB.prepare(
      "SELECT p.author, p.dep, p.arr, p.aircraft FROM likes l JOIN posts p ON p.post_id = l.post_id WHERE l.account_id = ?1 ORDER BY l.rowid DESC LIMIT ?2"
    ).bind(viewer, LIKES_READ)
  ]);
  const routes = /* @__PURE__ */ new Map();
  const airports = /* @__PURE__ */ new Map();
  const aircraft = /* @__PURE__ */ new Map();
  const note = (r, weight) => {
    const k = routeKey(r.dep, r.arr);
    if (k) routes.set(k, Math.max(routes.get(k) ?? 0, weight));
    for (const ap of [r.dep, r.arr]) if (ap) airports.set(ap, Math.max(airports.get(ap) ?? 0, weight));
    const f = aircraftFamily(r.aircraft);
    if (f) aircraft.set(f, Math.max(aircraft.get(f) ?? 0, weight));
  };
  for (const r of own.results) note(r, 1);
  const likedAuthors = /* @__PURE__ */ new Map();
  for (const r of likes.results) {
    if (r.author === viewer) continue;
    likedAuthors.set(r.author, (likedAuthors.get(r.author) ?? 0) + 1);
    note(r, 0.5);
  }
  return {
    affinity: { follows: new Set(follows.results.map((r) => r.id)), likedAuthors, routes, airports, aircraft },
    blocked: new Set(blocks.results.map((r) => r.id))
  };
}
async function likedAmong(env, viewer, ids) {
  if (!viewer || !ids.length) return /* @__PURE__ */ new Set();
  const res = await env.DB.prepare("SELECT post_id FROM likes WHERE account_id = ?1 AND post_id IN (SELECT value FROM json_each(?2))").bind(viewer, JSON.stringify(ids)).all();
  return new Set(res.results.map((r) => r.post_id));
}
async function forYou(env, secret, url, viewer, ctx) {
  const q = url.searchParams;
  const n = Math.min(MAX_PAGE_SIZE, Math.max(1, Math.floor(Number(q.get("limit") ?? PAGE_SIZE)) || PAGE_SIZE));
  const topic = parseTopic(q);
  const before = q.get("before");
  const cursor = before ? decodeCursor(before) : null;
  if (before && !cursor) throw new HttpError(400, "bad_cursor");
  const nowMs = Date.now();
  const personal = viewer ? await readerData(env, viewer) : { affinity: NO_AFFINITY, blocked: /* @__PURE__ */ new Set() };
  const shows = (r) => r.author_status === "active" && r.author !== viewer && !personal.blocked.has(r.author);
  let page;
  let next = null;
  let state = "off";
  let rows;
  if (cursor?.mode === "h") {
    if (topic) throw new HttpError(400, "bad_cursor");
    const window = n;
    let from = { hot: cursor.hot, id: cursor.id };
    rows = [];
    let shown = [];
    for (let round = 0; round < TAIL_ROUNDS && shown.length === 0; round++) {
      const tq = tailQuery(from.hot, from.id, window);
      const res = await env.DB.prepare(tq.text).bind(...tq.params).all();
      const low = lowest(res.results);
      rows = rows.concat(res.results);
      shown = res.results.filter(shows);
      next = low && res.results.length >= window ? { mode: "h", hot: low.hot_score, id: low.post_id } : null;
      if (!next) break;
      from = { hot: next.hot, id: next.id };
    }
    page = arrange(rankCandidates(shown.map(toCandidate), personal.affinity, nowMs));
  } else {
    const ttl = forYouCacheSeconds(env);
    const at = cursor ? cursor.at : nowMs;
    const bucket = cursor ? cursor.bucket : ttl > 0 ? Math.floor(nowMs / (ttl * 1e3)) : 0;
    const set = await candidates(env, url, bucket, ttl, ctx);
    rows = set.rows;
    state = set.state;
    const allowed = rows.filter(shows).map(toCandidate).filter((c) => matchesTopic(c, topic));
    const arranged = arrange(rankCandidates(allowed, personal.affinity, at));
    const slice = pageAfter(arranged, cursor, n);
    page = slice.posts;
    const last = page[page.length - 1];
    if (slice.more && last) next = { mode: "c", at, bucket, score: last.score, id: last.c.id };
    else if (set.full && !topic) {
      const low = lowest(rows);
      if (low) next = { mode: "h", hot: low.hot_score, id: low.post_id };
    }
  }
  const byId = new Map(rows.map((r) => [r.post_id, r]));
  const liked = await likedAmong(env, viewer, page.map((s) => s.c.id));
  const nowSec = Math.floor(nowMs / 1e3);
  const posts = await Promise.all(
    page.map((s) => {
      const row = byId.get(s.c.id);
      return postJSON({ ...row, liked: liked.has(row.post_id) ? 1 : 0 }, viewer, secret, url.origin, nowSec);
    })
  );
  return json({ posts, next: next ? encodeCursor(next) : null }, 200, { "x-foryou-cache": state });
}
function tallyTrending(rows, top = TRENDING_TOP) {
  const tallies = { airport: /* @__PURE__ */ new Map(), aircraft: /* @__PURE__ */ new Map() };
  const add2 = (kind, key, r) => {
    let t = tallies[kind].get(key);
    if (!t) tallies[kind].set(key, t = { posts: 0, authors: /* @__PURE__ */ new Set(), likes: 0 });
    t.posts++;
    t.authors.add(r.author);
    t.likes += r.like_count;
  };
  for (const r of rows) {
    const ends = new Set([r.dep, r.arr].filter((x) => !!x && /^[A-Z]{3}$/.test(x)));
    for (const ap of ends) add2("airport", ap, r);
    const f = aircraftFamily(r.aircraft);
    if (f) add2("aircraft", f, r);
  }
  const ranked = (m) => [...m.entries()].map(([key, t]) => ({ key, posts: t.posts, authors: t.authors.size, likes: t.likes })).sort((a, b) => b.authors - a.authors || b.posts - a.posts || b.likes - a.likes || (a.key < b.key ? -1 : a.key > b.key ? 1 : 0)).slice(0, top);
  return { airport: ranked(tallies.airport), aircraft: ranked(tallies.aircraft) };
}
function trendingQuery(since) {
  return {
    text: `SELECT q.dep, q.arr, q.aircraft, q.author, q.like_count FROM posts q
      WHERE q.status = 'visible' AND q.created_at > ?
        AND EXISTS (SELECT 1 FROM accounts x WHERE x.account_id = q.author AND x.status = 'active')
      ORDER BY q.created_at DESC LIMIT ?`,
    params: [since, TRENDING_POSTS_READ]
  };
}
async function refreshTrending(env, nowMs) {
  const q = trendingQuery(nowMs - TRENDING_HOURS * 36e5);
  const res = await env.DB.prepare(q.text).bind(...q.params).all();
  const t = tallyTrending(res.results);
  const insert2 = "INSERT INTO trending (kind, rank, key, posts, authors, likes, computed_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)";
  const stmts = [env.DB.prepare("DELETE FROM trending"), env.DB.prepare(insert2).bind("counted", 0, "", 0, 0, 0, nowMs)];
  for (const kind of ["airport", "aircraft"]) {
    t[kind].forEach((x, i) => stmts.push(env.DB.prepare(insert2).bind(kind, i + 1, x.key, x.posts, x.authors, x.likes, nowMs)));
  }
  await env.DB.batch(stmts);
  return t;
}
function trendingDue(now, slot, lastMs, busy) {
  if (lastMs === null) return true;
  if (busy) return false;
  const age = now - Math.floor(lastMs / 1e3);
  if (TRENDING_SLOTS.includes(slot) && age >= TRENDING_MIN_AGE_SECONDS) return true;
  return slot !== 0 && age >= TRENDING_STALE_SECONDS;
}
async function refreshTrendingIfDue(env, now, opts = {}) {
  const slot = opts.slot ?? Math.floor(now % 3600 / 600);
  const last = await env.DB.prepare("SELECT MAX(computed_at) AS at FROM trending").first();
  if (!trendingDue(now, slot, last?.at ?? null, opts.busy ?? false)) return false;
  await refreshTrending(env, now * 1e3);
  return true;
}
async function trending(env, url, ctx) {
  const ttl = forYouCacheSeconds(env) > 0 ? TRENDING_CACHE_SECONDS : 0;
  const cache = ttl > 0 ? edgeCache() : null;
  const key = new Request(`${url.origin}/feed-cache/v1/trending`);
  const hit = cache ? await cache.match(key) : void 0;
  if (hit) return json(await hit.json(), 200, { "x-foryou-cache": "hit" });
  const res = await env.DB.prepare("SELECT kind, rank, key, posts, authors, likes, computed_at FROM trending ORDER BY kind, rank LIMIT 40").all();
  const pick = (kind) => res.results.filter((r) => r.kind === kind).map((r) => ({ key: r.key, posts: r.posts, authors: r.authors, likes: r.likes }));
  const computedAt = res.results.length ? Math.max(...res.results.map((r) => r.computed_at)) : null;
  const body = { airports: pick("airport"), aircraft: pick("aircraft"), hours: TRENDING_HOURS, computedAt };
  if (cache) {
    const copy = new Response(JSON.stringify(body), { headers: { "content-type": "application/json", "cache-control": `public, max-age=${ttl}` } });
    await later(ctx, cache.put(key, copy));
  }
  return json(body, 200, { "x-foryou-cache": cache ? "miss" : "off" });
}

// src/push.ts
var noPush = {
  enabled: false,
  async send() {
    return { deadTokens: [], retry: false };
  }
};
function settings(env) {
  const e = env;
  if (e.PUSH_ENABLED?.trim() !== "1") return null;
  const keyId = e.APNS_KEY_ID?.trim(), teamId = e.APNS_TEAM_ID?.trim(), key = e.APNS_PRIVATE_KEY?.trim(), topic = e.APNS_TOPIC?.trim();
  if (!keyId || !teamId || !key || !topic) return null;
  return { APNS_KEY_ID: keyId, APNS_TEAM_ID: teamId, APNS_PRIVATE_KEY: key, APNS_TOPIC: topic, sandbox: e.APNS_SANDBOX?.trim() === "1" };
}
function pushEnabled(env) {
  return settings(env) !== null;
}
function pushSender(env, fetcher = fetch) {
  const s = settings(env);
  return s ? new ApnsSender(s.APNS_KEY_ID, s.APNS_TEAM_ID, s.APNS_PRIVATE_KEY, s.APNS_TOPIC, s.sandbox, fetcher) : noPush;
}
function base64url(bytes) {
  let s = "";
  for (const b of bytes) s += String.fromCharCode(b);
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}
function pemBody(pem) {
  const b64 = pem.replace(/-----[A-Z ]+-----/g, "").replace(/\s+/g, "");
  const bin = atob(b64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}
var TOKEN_SECONDS = 50 * 60;
var cachedToken = null;
async function providerToken(keyId, teamId, pem, now) {
  const cacheKey = `${keyId}:${teamId}`;
  if (cachedToken && cachedToken.key === cacheKey && now - cachedToken.iat < TOKEN_SECONDS) return cachedToken.jwt;
  const key = await crypto.subtle.importKey("pkcs8", pemBody(pem), { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
  const enc2 = new TextEncoder();
  const head = base64url(enc2.encode(JSON.stringify({ alg: "ES256", kid: keyId })));
  const claims = base64url(enc2.encode(JSON.stringify({ iss: teamId, iat: now })));
  const sig = new Uint8Array(await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, enc2.encode(`${head}.${claims}`)));
  const jwt = `${head}.${claims}.${base64url(sig)}`;
  cachedToken = { key: cacheKey, jwt, iat: now };
  return jwt;
}
function apnsPayload(m) {
  const aps = {
    alert: { "loc-key": m.locKey, "loc-args": m.locArgs, body: m.body },
    sound: "default"
  };
  if (m.threadId) aps["thread-id"] = m.threadId;
  return m.postId ? { aps, postId: m.postId } : { aps };
}
var ApnsSender = class {
  constructor(keyId, teamId, pem, topic, sandbox, fetcher) {
    this.keyId = keyId;
    this.teamId = teamId;
    this.pem = pem;
    this.topic = topic;
    this.sandbox = sandbox;
    this.fetcher = fetcher;
  }
  enabled = true;
  async send(tokens, message) {
    const out = { deadTokens: [], retry: false };
    if (tokens.length === 0) return out;
    const jwt = await providerToken(this.keyId, this.teamId, this.pem, Math.floor(Date.now() / 1e3));
    const host = this.sandbox ? "https://api.sandbox.push.apple.com" : "https://api.push.apple.com";
    const body = JSON.stringify(apnsPayload(message));
    let delivered = 0, failed = 0;
    for (const token of tokens) {
      try {
        const r = await this.fetcher(`${host}/3/device/${token}`, {
          method: "POST",
          headers: {
            authorization: `bearer ${jwt}`,
            "apns-topic": this.topic,
            "apns-push-type": "alert",
            "apns-priority": "10",
            "content-type": "application/json"
          },
          body,
          signal: AbortSignal.timeout(5e3)
        });
        if (r.status === 200) {
          delivered++;
          continue;
        }
        const reason = (await r.json().catch(() => ({}))).reason ?? "";
        if (r.status === 410 || reason === "BadDeviceToken" || reason === "Unregistered" || reason === "DeviceTokenNotForTopic") {
          out.deadTokens.push(token);
        } else if (r.status === 429 || r.status >= 500) {
          failed++;
        }
      } catch {
        failed++;
      }
    }
    out.retry = failed > 0 && delivered === 0;
    return out;
  }
};

// src/activity.ts
var ACTIVITY_PAGE = 100;
var MAX_ACTIVITY_PAGE = 200;
var UNREAD_CAP = 99;
var MAX_MENTIONS = 5;
var ACTIVITY_RETENTION_DAYS = 90;
var ACTIVITY_CLEANUP_ROWS = 500;
var FOLLOW_GROUP_MS = 24 * 3600 * 1e3;
var GROUP_FACES = 3;
var MAX_PUSH_TOKENS = 5;
var PUSH_BATCH = 20;
var MENTION_FOLLOWERS = 500;
var MENTION_COMMENTERS = 200;
var ACTIVITY_LIMITS = {
  /** Captions or comments per hour whose @mentions notify anyone. Past it, the text still posts but tells nobody. */
  mentionsPerHour: 20,
  mentionsPerHourPerIp: 100
};
function activityLimits(env) {
  return configured(env, ACTIVITY_LIMITS);
}
function activityFeatures(env) {
  const on = Boolean(env.FEED_SECRET);
  return { socialActivity: on, socialPush: on && pushEnabled(env) };
}
var RECOUNT = `(SELECT COUNT(*) FROM (SELECT 1 FROM activity a2 WHERE a2.recipient = activity_seen.account_id
    AND a2.activity_id > activity_seen.seen_id LIMIT ${UNREAD_CAP + 1}))`;
var SAME_ROW = "actor = ?3 AND recipient = ?1 AND kind = ?2 AND post_id = ?4 AND comment_id = ?5";
function insert(env, recipient, kind, actor, postId, commentId, at) {
  const out = [
    env.DB.prepare(
      `INSERT OR IGNORE INTO activity (recipient, kind, actor, post_id, comment_id, created_at)
       SELECT ?1, ?2, ?3, ?4, ?5, ?6
       WHERE ?1 <> ?3
         AND NOT EXISTS (SELECT 1 FROM blocks WHERE blocker = ?1 AND blocked = ?3)
         AND NOT EXISTS (SELECT 1 FROM blocks WHERE blocker = ?3 AND blocked = ?1)`
    ).bind(recipient, kind, actor, postId, commentId, at),
    // An upsert changes one row either way, so the outbox below can chain on it in turn.
    env.DB.prepare(
      `INSERT INTO activity_seen (account_id, seen_id, unread) SELECT ?1, 0, 1 WHERE changes() = 1
       ON CONFLICT (account_id) DO UPDATE SET unread = activity_seen.unread + 1`
    ).bind(recipient)
  ];
  if (pushEnabled(env)) {
    out.push(
      env.DB.prepare(`INSERT INTO push_outbox (activity_id, created_at) SELECT activity_id, ?6 FROM activity WHERE ${SAME_ROW} AND changes() = 1`).bind(
        recipient,
        kind,
        actor,
        postId,
        commentId,
        at
      )
    );
  }
  return out;
}
function recount(env, recipient, kind, actor, postId, delta) {
  return env.DB.prepare(
    `UPDATE activity_seen SET unread = MAX(0, unread + ?6)
     WHERE account_id = ?1 AND changes() = 1
       AND EXISTS (SELECT 1 FROM activity WHERE ${SAME_ROW} AND activity_id > activity_seen.seen_id)`
  ).bind(recipient, kind, actor, postId, "", delta);
}
function likeActivity(env, postAuthor, actor, postId, on) {
  const again = recount(env, postAuthor, "like", actor, postId, on ? 1 : -1);
  return on ? [again, ...insert(env, postAuthor, "like", actor, postId, "", Date.now())] : [again];
}
function followActivity(env, followee, actor, on) {
  const again = recount(env, followee, "follow", actor, "", on ? 1 : -1);
  return on ? [again, ...insert(env, followee, "follow", actor, "", "", Date.now())] : [again];
}
function blockActivity(env, a, b) {
  return [
    env.DB.prepare("DELETE FROM activity WHERE actor = ?1 AND recipient = ?2").bind(a, b),
    env.DB.prepare("DELETE FROM activity WHERE actor = ?1 AND recipient = ?2").bind(b, a),
    env.DB.prepare(`UPDATE activity_seen SET unread = ${RECOUNT} WHERE account_id IN (?1, ?2)`).bind(a, b)
  ];
}
function accountActivityDeletes(env, accountId) {
  return [
    env.DB.prepare("DELETE FROM activity WHERE recipient = ?1").bind(accountId),
    env.DB.prepare("DELETE FROM activity WHERE actor = ?1").bind(accountId),
    env.DB.prepare("DELETE FROM activity_seen WHERE account_id = ?1").bind(accountId),
    env.DB.prepare("DELETE FROM push_tokens WHERE account_id = ?1").bind(accountId)
  ];
}
async function commentActivity(env, postAuthor, actor, postId, commentId, text, ip, now) {
  const at = Date.now();
  const out = insert(env, postAuthor, "comment", actor, postId, commentId, at);
  const named = await mentionedAccounts(env, actor, postId, text, ip, now, postAuthor);
  for (const id of named) out.push(...insert(env, id, "mention", actor, postId, commentId, at));
  return out;
}
async function captionActivity(env, actor, postId, caption, ip, now) {
  const named = await mentionedAccounts(env, actor, null, caption, ip, now);
  const at = Date.now();
  return named.flatMap((id) => insert(env, id, "mention", actor, postId, "", at));
}
var MENTION = /(^|[^\p{L}\p{N}_@.])@([\p{L}\p{N}_.]{2,40})/gu;
function mentionKey(name) {
  return name.normalize("NFKC").toLocaleLowerCase("en").replace(/[^\p{L}\p{N}_]/gu, "");
}
function mentionTokens(text) {
  const out = [];
  for (const m of text.matchAll(MENTION)) {
    const key = mentionKey(m[2]);
    if (key.length >= 2 && !out.includes(key)) out.push(key);
    if (out.length === MAX_MENTIONS) break;
  }
  return out;
}
async function mentionedAccounts(env, actor, postId, text, ip, now, skip = null) {
  const tokens = mentionTokens(text);
  if (tokens.length === 0) return [];
  const rows = await env.DB.prepare(
    `SELECT a.account_id, a.display_name FROM accounts a
     WHERE a.status = 'active' AND a.account_id <> ?1 AND a.account_id IN (
       SELECT followee FROM follows WHERE follower = ?1
       UNION SELECT follower FROM (SELECT follower FROM follows WHERE followee = ?1 LIMIT ?3)
       UNION SELECT author FROM posts WHERE post_id = ?2
       UNION SELECT author FROM (SELECT author FROM comments WHERE post_id = ?2 ORDER BY created_at DESC LIMIT ?4)
     )`
  ).bind(actor, postId ?? "", MENTION_FOLLOWERS, MENTION_COMMENTERS).all();
  const byKey = /* @__PURE__ */ new Map();
  for (const r of rows.results) {
    const k = mentionKey(r.display_name);
    if (tokens.includes(k)) byKey.set(k, [...byKey.get(k) ?? [], r.account_id]);
  }
  const found = tokens.flatMap((t) => {
    const ids = byKey.get(t) ?? [];
    return ids.length === 1 && ids[0] !== skip ? ids : [];
  });
  if (found.length === 0) return [];
  const lim = activityLimits(env);
  try {
    await enforce(env.DB, now, [
      [`mention:${actor}`, lim.mentionsPerHour, 3600],
      [`mention:ip:${ip}`, lim.mentionsPerHourPerIp, 3600]
    ]);
  } catch (e) {
    if (e instanceof HttpError && e.status === 429) return [];
    throw e;
  }
  return [...new Set(found)];
}
var SNIPPET = 140;
function snippet(s) {
  if (!s) return null;
  const one = s.replace(/\s+/g, " ").trim();
  const chars = [...one];
  return chars.length > SNIPPET ? chars.slice(0, SNIPPET - 1).join("") + "\u2026" : one;
}
function coalesce(rows, seenId) {
  const groups = [];
  const likeGroups = /* @__PURE__ */ new Map();
  const people2 = /* @__PURE__ */ new Map();
  let openFollow = null;
  const start = (r, key) => {
    const g = {
      key,
      kind: r.kind,
      actors: [],
      count: 0,
      postId: r.post_id || null,
      photoId: r.photo_id,
      hasThumb: Boolean(r.has_thumb),
      text: r.kind === "comment" || r.kind === "mention" && r.comment_id ? snippet(r.comment_body) : r.kind === "mention" ? snippet(r.caption) : null,
      mentionIn: r.kind === "mention" ? r.comment_id ? "comment" : "post" : null,
      createdAt: r.created_at,
      newestId: r.activity_id,
      oldestId: r.activity_id,
      unread: false
    };
    groups.push(g);
    people2.set(g, /* @__PURE__ */ new Set());
    return g;
  };
  const add2 = (g, r) => {
    const seen = people2.get(g);
    if (!seen.has(r.actor)) {
      seen.add(r.actor);
      if (g.actors.length < GROUP_FACES) g.actors.push({ id: r.actor, displayName: r.actor_name, following: r.following === 1 });
    }
    g.count = Math.max(seen.size, g.kind === "like" ? r.like_count ?? 0 : 0);
    g.oldestId = Math.min(g.oldestId, r.activity_id);
    if (r.activity_id > seenId) g.unread = true;
  };
  for (const r of rows) {
    let g;
    if (r.kind === "like") {
      g = likeGroups.get(r.post_id) ?? start(r, `like:${r.post_id}`);
      likeGroups.set(r.post_id, g);
    } else if (r.kind === "follow") {
      if (openFollow && openFollow.createdAt - r.created_at < FOLLOW_GROUP_MS) {
        g = openFollow;
      } else {
        g = start(r, `follow:${r.activity_id}`);
        openFollow = g;
      }
    } else if (r.kind === "comment") {
      g = start(r, `comment:${r.comment_id}`);
    } else {
      g = start(r, `mention:${r.post_id}:${r.comment_id}`);
    }
    add2(g, r);
  }
  return groups;
}
async function requireViewer(env, keyId) {
  const a = await env.DB.prepare("SELECT a.account_id, a.status FROM account_keys k JOIN accounts a ON a.account_id = k.account_id WHERE k.key_id = ?1").bind(keyId).first();
  if (!a) throw new HttpError(403, "no_account");
  if (a.status !== "active") throw new HttpError(403, "account_suspended");
  return a;
}
var WINDOW = "SELECT activity_id FROM activity WHERE recipient = ?1 AND activity_id < ?2 ORDER BY activity_id DESC LIMIT ?3";
var STILL_TRUE = `(act.kind <> 'like' OR EXISTS (SELECT 1 FROM likes l WHERE l.post_id = act.post_id AND l.account_id = act.actor))
    AND (act.kind <> 'follow' OR EXISTS (SELECT 1 FROM follows fo WHERE fo.follower = act.actor AND fo.followee = act.recipient))`;
var PAGE_SQL = `WITH win AS (${WINDOW})
  SELECT act.activity_id, act.kind, act.actor, ac.display_name AS actor_name, act.post_id, act.comment_id, act.created_at,
    p.photo_id, ph.has_thumb, ph.width, ph.height, p.like_count, p.caption, c.body AS comment_body,
    EXISTS (SELECT 1 FROM follows f WHERE f.follower = ?1 AND f.followee = act.actor) AS following
  FROM win
  JOIN activity act ON act.activity_id = win.activity_id
  JOIN accounts ac ON ac.account_id = act.actor
  LEFT JOIN posts p ON act.post_id <> '' AND p.post_id = act.post_id
  LEFT JOIN photos ph ON ph.photo_id = p.photo_id
  LEFT JOIN comments c ON act.comment_id <> '' AND c.comment_id = act.comment_id
  WHERE ac.status = 'active'
    AND ${STILL_TRUE}
    AND (act.post_id = '' OR p.status = 'visible' OR (p.status = 'held' AND p.author = ?1))
    AND (act.comment_id = '' OR c.status = 'visible')
    AND act.actor NOT IN (SELECT blocked FROM blocks WHERE blocker = ?1)
    AND act.actor NOT IN (SELECT blocker FROM blocks WHERE blocked = ?1)
  ORDER BY act.activity_id DESC`;
var UNREAD_SQL = `SELECT a.status, COALESCE(s.unread, 0) AS unread
  FROM account_keys k JOIN accounts a ON a.account_id = k.account_id
  LEFT JOIN activity_seen s ON s.account_id = a.account_id
  WHERE k.key_id = ?1`;
async function handleActivity(req, env, url, path, keyId) {
  const m = req.method;
  if (path === "/activity" && m === "GET") return listActivity(env, url, await requireViewer(env, keyId));
  if (path === "/activity/unread" && m === "GET") return unread(env, keyId);
  if (path === "/activity/seen" && m === "POST") return markSeen(env, await requireViewer(env, keyId), await readJSON(req, 1024));
  if (path === "/push" && (m === "PUT" || m === "DELETE")) return pushToken(env, await requireViewer(env, keyId), await readJSON(req, 1024), m === "PUT");
  throw new HttpError(404, "not_found");
}
async function listActivity(env, url, v) {
  const q = url.searchParams;
  const n = Math.min(MAX_ACTIVITY_PAGE, Math.max(1, Math.floor(Number(q.get("limit") ?? ACTIVITY_PAGE)) || ACTIVITY_PAGE));
  const before = q.get("before");
  if (before !== null && !/^\d{1,15}$/.test(before)) throw new HttpError(400, "bad_cursor");
  const cursor = before === null ? Number.MAX_SAFE_INTEGER : Number(before);
  const [rows, win, seen] = await env.DB.batch([
    env.DB.prepare(PAGE_SQL).bind(v.account_id, cursor, n),
    env.DB.prepare(`SELECT MIN(activity_id) AS lo, COUNT(*) AS n FROM (${WINDOW})`).bind(v.account_id, cursor, n),
    env.DB.prepare("SELECT seen_id FROM activity_seen WHERE account_id = ?1").bind(v.account_id)
  ]);
  const seenId = seen.results[0]?.seen_id ?? 0;
  const w = win.results[0];
  const groups = coalesce(rows.results, seenId);
  const secret = env.FEED_SECRET;
  const now = Math.floor(Date.now() / 1e3);
  const out = await Promise.all(
    groups.map(async (g) => ({
      key: g.key,
      kind: g.kind,
      actors: g.actors,
      count: g.count,
      post: g.postId ? {
        id: g.postId,
        thumbURL: g.photoId ? url.origin + await readPath(secret, g.photoId, g.hasThumb ? "thumb" : "full", now) : null
      } : null,
      text: g.text,
      mentionIn: g.mentionIn,
      createdAt: g.createdAt,
      unread: g.unread,
      newestId: g.newestId,
      oldestId: g.oldestId
    }))
  );
  const next = w && w.n === n && w.lo !== null ? String(w.lo) : null;
  return json({ groups: out, next, seenId });
}
async function unread(env, keyId) {
  const row = await env.DB.prepare(UNREAD_SQL).bind(keyId).first();
  if (!row) throw new HttpError(403, "no_account");
  if (row.status !== "active") throw new HttpError(403, "account_suspended");
  const n = Math.max(0, row.unread);
  return json({ unread: Math.min(n, UNREAD_CAP), more: n > UNREAD_CAP });
}
async function markSeen(env, v, body) {
  const upTo = body.upTo == null ? Number.MAX_SAFE_INTEGER : body.upTo;
  if (typeof upTo !== "number" || !Number.isSafeInteger(upTo) || upTo < 0) throw new HttpError(400, "bad_seen");
  const [, counted] = await env.DB.batch([
    env.DB.prepare(
      `INSERT INTO activity_seen (account_id, seen_id)
       VALUES (?1, MIN(?2, COALESCE((SELECT activity_id FROM activity WHERE recipient = ?1 ORDER BY activity_id DESC LIMIT 1), 0)))
       ON CONFLICT (account_id) DO UPDATE SET seen_id = MAX(activity_seen.seen_id, excluded.seen_id)`
    ).bind(v.account_id, upTo),
    env.DB.prepare(`UPDATE activity_seen SET unread = ${RECOUNT} WHERE account_id = ?1 RETURNING seen_id, unread`).bind(v.account_id)
  ]);
  const row = counted.results[0];
  const n = row?.unread ?? 0;
  return json({ seenId: row?.seen_id ?? 0, unread: Math.min(n, UNREAD_CAP), more: n > UNREAD_CAP });
}
async function pushToken(env, v, body, on) {
  if (!pushEnabled(env)) throw new HttpError(501, "push_disabled");
  const token = typeof body.token === "string" ? body.token.toLowerCase() : "";
  if (!/^[0-9a-f]{64,200}$/.test(token)) throw new HttpError(400, "bad_token");
  if (!on) {
    await env.DB.prepare("DELETE FROM push_tokens WHERE account_id = ?1 AND token = ?2").bind(v.account_id, token).run();
    return json({ push: false });
  }
  await env.DB.batch([
    env.DB.prepare("DELETE FROM push_tokens WHERE token = ?1 AND account_id <> ?2").bind(token, v.account_id),
    env.DB.prepare("INSERT INTO push_tokens (account_id, token, created_at) VALUES (?1, ?2, ?3) ON CONFLICT (account_id, token) DO UPDATE SET created_at = excluded.created_at").bind(
      v.account_id,
      token,
      Date.now()
    ),
    env.DB.prepare(
      `DELETE FROM push_tokens WHERE account_id = ?1 AND token NOT IN
         (SELECT token FROM push_tokens WHERE account_id = ?1 ORDER BY created_at DESC LIMIT ?2)`
    ).bind(v.account_id, MAX_PUSH_TOKENS)
  ]);
  return json({ push: true });
}
function pushMessage(kind, actorName, postId, text) {
  const short = snippet(text) ?? "";
  switch (kind) {
    case "like":
      return { locKey: "push.activity.like", locArgs: [actorName], body: `${actorName} liked your post.`, postId, threadId: `post:${postId}` };
    case "comment":
      return { locKey: "push.activity.comment", locArgs: [actorName, short], body: `${actorName} commented: ${short}`, postId, threadId: `post:${postId}` };
    case "mention":
      return { locKey: "push.activity.mention", locArgs: [actorName], body: `${actorName} mentioned you.`, postId, threadId: `post:${postId}` };
    default:
      return { locKey: "push.activity.follow", locArgs: [actorName], body: `${actorName} started following you.`, threadId: "follows" };
  }
}
async function drainPush(env, sender = pushSender(env)) {
  if (!sender.enabled) return 0;
  const claimed = await env.DB.prepare(
    "DELETE FROM push_outbox WHERE outbox_id IN (SELECT outbox_id FROM push_outbox ORDER BY outbox_id LIMIT ?1) RETURNING outbox_id, activity_id, attempts, created_at"
  ).bind(PUSH_BATCH).all();
  if (claimed.results.length === 0) return 0;
  const ids = JSON.stringify(claimed.results.map((r) => r.activity_id));
  const [acts, tokens] = await env.DB.batch([
    env.DB.prepare(
      `SELECT act.activity_id, act.recipient, act.kind, act.post_id, ac.display_name AS actor_name, c.body AS comment_body
       FROM activity act JOIN accounts ac ON ac.account_id = act.actor AND ac.status = 'active'
       LEFT JOIN comments c ON act.comment_id <> '' AND c.comment_id = act.comment_id
       WHERE act.activity_id IN (SELECT value FROM json_each(?1))`
    ).bind(ids),
    env.DB.prepare(
      "SELECT account_id, token FROM push_tokens WHERE account_id IN (SELECT recipient FROM activity WHERE activity_id IN (SELECT value FROM json_each(?1)))"
    ).bind(ids)
  ]);
  const byRecipient = /* @__PURE__ */ new Map();
  for (const t of tokens.results) byRecipient.set(t.account_id, [...byRecipient.get(t.account_id) ?? [], t.token]);
  const rows = new Map(acts.results.map((r) => [r.activity_id, r]));
  const dead = /* @__PURE__ */ new Set();
  const again = [];
  let sent = 0;
  for (const c of claimed.results) {
    const r = rows.get(c.activity_id);
    const to = r ? byRecipient.get(r.recipient) ?? [] : [];
    if (!r || to.length === 0) continue;
    const result = await sender.send(to, pushMessage(r.kind, r.actor_name, r.post_id, r.comment_body));
    result.deadTokens.forEach((t) => dead.add(t));
    if (result.retry && c.attempts < 2) {
      again.push(env.DB.prepare("INSERT INTO push_outbox (activity_id, attempts, created_at) VALUES (?1, ?2, ?3)").bind(c.activity_id, c.attempts + 1, c.created_at));
    } else if (!result.retry) {
      sent++;
    }
  }
  if (dead.size) again.push(env.DB.prepare("DELETE FROM push_tokens WHERE token IN (SELECT value FROM json_each(?1))").bind(JSON.stringify([...dead])));
  if (again.length) await env.DB.batch(again);
  return sent;
}
function afterSocialRequest(env, req, ctx, res) {
  if (req.method !== "GET" && ctx && res.ok && pushEnabled(env)) ctx.waitUntil(drainPush(env).catch(() => 0));
  return res;
}
async function cleanupActivity(env, now) {
  const cutoff = (now - ACTIVITY_RETENTION_DAYS * 86400) * 1e3;
  const [old] = await env.DB.batch([
    env.DB.prepare(
      `DELETE FROM activity WHERE activity_id IN
         (SELECT activity_id FROM (SELECT activity_id, created_at FROM activity ORDER BY activity_id LIMIT ?2) WHERE created_at < ?1)`
    ).bind(cutoff, ACTIVITY_CLEANUP_ROWS),
    env.DB.prepare(
      `DELETE FROM push_outbox WHERE outbox_id IN
         (SELECT outbox_id FROM (SELECT outbox_id, created_at FROM push_outbox ORDER BY outbox_id LIMIT ?2) WHERE created_at < ?1)`
    ).bind((now - 86400) * 1e3, ACTIVITY_CLEANUP_ROWS)
  ]);
  if (pushEnabled(env)) await drainPush(env);
  return old.meta.changes ?? 0;
}

// src/airportCountries.ts
var LIST2 = [
  "Afghanistan|FBD HEA JAA KBL KDH KHT MMZ MZR OAI UND",
  "Albania|KFZ TIA",
  "Algeria|AAE ALG AZR BJA BLJ BMW BSK BUJ CBH CFK CZL DJG EBH ELG ELU GHA GJL HME HRM IAM INZ LOO MUW MZW OGX ORN QSF TAF TEE TGR TID TIN TLM TMR TMX VVZ",
  "American Samoa|FTI OFU PPG",
  "Angola|BUG CAB CBT DUE GXG LAD LUO MEG MSZ NBJ NDD NOV PBN SDD SPP SSY SVP SZA UGO VHC VPE XGN",
  "Anguilla|AXA",
  "Antigua and Barbuda|ANU BBQ",
  "Argentina|AEP AFA AOL APZ BHI BRC CNQ COC COR CPC CRD CTC CUT EHL EPA EQS EZE FMA FTE GGS GHU GPO IGR IRJ JUJ LGS LHS LPG LUQ MCS MDQ MDZ NEC NQN OES ORA OYA OYO PEH PMQ PMY PRA PSS PUD RCQ RCU RDS REL RES RGA RGL RHD ROS RSA RYO RZA SDE SFN SLA SST TDL TTG TUC UAQ ULA USH UZU VDM VDR VLG VME",
  "Armenia|EVN LWN",
  "Aruba|AUA",
  "Australia|ABM ABX ADL ALH ARM ARY ASP AUU AVV AYQ BCI BDB BDD BEU BHQ BHS BKQ BLN BLT BME BNE BNK BQB BQL BRK BRT BSJ BUC BVI BWQ BWT BWU BXG BZD CAZ CBR CCL CDU CED CFS CKW CMA CMD CMQ CNB CNC CNJ CNS COJ CPD CTL CTN CUQ CVC CVQ CWT CWW CYG DBO DCN DGE DMD DNQ DPO DRB DRN DRW DYA ECH EDR ELC EMD EPR FIZ FLS FOS FRB GET GFF GFN GIC GLI GLT GOV GPN GTE GUH GUL GYZ HBA HCQ HGD HID HIS HLT HOK HSM HTI HTU HVB HXX IRG ISA IVR JAD JCK KAX KFG KGC KGI KGY KNS KNX KPS KQR KRA KRB KTA KTR KUG KWM LBH LDH LEA LEL LER LGH LHG LNO LRE LST LSY LVO MBW MCV MCY MEB MEL MGB MGT MHU MIM MJK MKR MKY MMG MNG MOV MQL MRG MRZ MYA MYI NAA NGA NLF NOA NRA NTL NTN OAG OKR OKY OLP ONG OOD OOL OOM PBO PER PHE PKE PKT PLO PMK PPI PPP PQQ PTJ PUG PXH QRM RAM RCM RMA RMK ROK RPM RRE SBR SGO SHT SIO SNB SWC SWH SXE SYD SYU TCA TEF TEM TGN THG TMW TRO TSV TUM TYB UBB ULP WEI WGA WGE WGT WHB WIN WKB WME WNR WOL WSI WTB WUN WWY WYA XMY XRH XTG ZNE",
  "Austria|GRZ INN KLU LNZ SZG VIE",
  "Azerbaijan|GBB GNJ GYD LHL LLK NAJ ZTU ZXT",
  "Bahamas|ASD ATC AXP BIM CCZ CRI DCT ELH FPO GGT GHB GHC IGA LGI MAY MHH MYG NAS NMC NSB RSD SAQ SML TBI TCB TYM TZN ZSA",
  "Bahrain|BAH",
  "Bangladesh|BZL CGP CXB DAC IRD JSR RJH SPD ZYL",
  "Barbados|BGI",
  "Belarus|BQT GME GNA MSQ MVQ TXC VTB",
  "Belgium|ANR BRU CRL KJK LGG OST",
  "Belize|BGK BZE CUK CYC CZH DGA INB ORZ PLJ PND SJX SPR TZA",
  "Benin|COO",
  "Bermuda|BDA",
  "Bhutan|BUT GLU PBH YON",
  "Bolivia|BJO BYC CBB CCA CIJ GYA LPB ORU POI PSZ RBQ RIB SBL SRE SRZ TDD TJA UYU VLM VVI",
  "Bosnia and Herzegovina|BNX OMO SJJ TZL",
  "Botswana|BBK FRW GBE JWA MUB PKW SWX SXN",
  "Brazil|AAX AFL AJU AQA ARU ARX ATM AUX BAT BAZ BEL BFH BGX BPG BPS BRA BSB BVB BVH BVS BYO BZC CAC CAF CAU CAW CCM CDJ CEL CFB CGB CGH CGR CJZ CKS CLN CLV CMG CNF CPV CRQ CWB CXJ CZS DOU EEA FBE FEC FEN FLN FOR GEL GGF GGJ GIG GJM GRU GUJ GUZ GVR GYN IGU IMP IOS IPN IRZ ITA ITB IZA JCR JDF JDO JHF JJD JJG JOI JPA JPE JPR JSO JTC LAJ LAZ LBR LDB LEC LHN LIP MAB MAO MCP MCZ MEA MEU MGF MII MNX MOC MQH MVF NAT NVT OAL OPP OPS OYK PAV PET PFB PGZ PHB PLL PLU PMG PMW PNB PNZ POA POO PPB PTO PVH PYT RAO RBB RBR REC RIA ROO RRJ RTE SDU SET SJK SJL SJP SLZ SMT SNZ SOD SRA SSA SSZ STM TBT TEC TFF TGQ THE TJL TMT TOW TRQ TUR UBA UDI UMU UNA URG UVI VAG VAL VCP VDC VIX XAP",
  "British Indian Ocean Territory|NKW",
  "British Virgin Islands|EIS VIJ",
  "Brunei|BWN",
  "Bulgaria|BOJ GOZ JAM PDV SOF VAR",
  "Burkina Faso|BOY OUA",
  "Burma|AKY BMO BSX HEH KAW KET KHM KYP LIW LSH MDL MGZ MNU MOE MOG MWQ MYT NMS NYT NYU PBU RGN SNW THL TVY",
  "Burundi|BJM GID KRE",
  "Cambodia|BBM DSY KOS KTI PNH RBE SAI",
  "Cameroon|BFX BPC DLA FOM GOU MVR NGE NSI TKC YAO",
  "Canada|AKV CXH ILF KES KEW KIF LAK MSA PIW QBC SUR SYF WNN WPC WPL XBE XGR XKS XLB XPK XQU XRR XSI XTL YAA YAB YAC YAG YAH YAJ YAL YAM YAQ YAT YAV YAX YAY YAZ YBB YBC YBE YBF YBG YBI YBK YBL YBQ YBR YBT YBV YBW YBX YBY YCB YCC YCD YCE YCG YCH YCK YCL YCM YCN YCO YCQ YCR YCS YCY YDA YDB YDF YDG YDL YDN YDO YDP YDQ YDT YDV YEG YEK YEL YEM YEN YER YET YEV YEY YFA YFB YFC YFE YFH YFJ YFO YFR YFS YFX YGG YGH YGK YGL YGM YGN YGO YGP YGQ YGR YGT YGV YGW YGX YGZ YHA YHD YHF YHG YHH YHI YHK YHM YHN YHO YHP YHR YHT YHU YHY YHZ YIB YIF YIG YIK YIO YIV YJF YJN YKA YKD YKF YKG YKJ YKL YKQ YKU YKX YKY YLC YLD YLE YLH YLJ YLK YLL YLR YLT YLW YLY YMA YME YMF YMG YMH YMJ YML YMM YMN YMO YMP YMT YMX YNA YNC YND YNE YNL YNM YNO YNP YNS YOA YOC YOD YOG YOH YOJ YOO YOP YOS YOW YPA YPC YPE YPG YPH YPJ YPL YPM YPN YPO YPQ YPR YPS YPW YPX YPY YPZ YQA YQB YQC YQD YQF YQG YQH YQI YQK YQL YQM YQN YQQ YQR YQS YQT YQU YQV YQW YQX YQY YQZ YRA YRB YRF YRG YRI YRJ YRL YRO YRQ YRS YRT YRV YSB YSC YSF YSG YSH YSJ YSK YSL YSM YSN YSO YSP YST YSU YSY YTA YTD YTE YTF YTG YTH YTL YTM YTP YTQ YTR YTS YTZ YUD YUL YUT YUX YUY YVB YVC YVE YVM YVO YVP YVQ YVR YVV YVZ YWB YWG YWH YWJ YWK YWL YWM YWP YWS YWY YXC YXE YXH YXJ YXK YXL YXN YXP YXQ YXR YXS YXT YXU YXX YXY YXZ YYB YYC YYD YYE YYF YYG YYH YYJ YYL YYN YYQ YYR YYT YYU YYW YYY YYZ YZA YZE YZF YZG YZH YZP YZR YZS YZT YZU YZV YZW YZX YZZ ZBF ZBM ZEL ZEM ZFA ZFD ZFM ZFN ZGF ZGI ZGS ZJG ZJN ZKE ZLT ZMT ZNA ZPB ZRJ ZSJ ZST ZTB ZTM ZUC ZUM ZWL",
  "Cape Verde|BVC MMO RAI SFL SID SNE VXE",
  "Caribbean Netherlands|BON EUX SAB",
  "Cayman Islands|CYB GCM LYB",
  "Central African Republic|BBT BGF",
  "Chad|AEH FYT MQQ NDJ",
  "Chile|ANF ARI BBA CCH CCP CJC CNR CPO ESR GXQ IPC IQQ KNA LGR LSC MHC PMC PNT PUQ PZS SCL TLX TOQ TTC VLR WCH WPR WPU YAI ZAL ZCO ZIC ZOS ZPC",
  "China|AAT ACF ACX AEB AHJ AKA AKU AOG APJ AQG AVA AXF BAR BAV BFJ BFU BFY BHY BPE BPL BPX BSD BZX CAN CDE CGD CGO CGQ CHG CIF CIH CKG CNI CQW CSX CTU CWJ CZX DAT DAX DBC DCY DDG DDR DEJ DHH DIG DLC DLU DNH DOY DQA DSN DTU DXJ DYG DZH EHU ENH ENY ERL FOC FUG FUO FYJ FYN GHN GMQ GOQ GXH GYS GYU GZG HAK HBQ HCJ HCZ HDG HEK HET HFE HGH HIA HJB HJJ HLD HLH HMI HNG HNY HPG HQL HQQ HRB HSC HSN HTN HTT HUO HUZ HXD HYN HZA HZG HZH HZU INC IQM IQN JBK JDE JDZ JGD JGN JGS JHG JIC JIQ JIU JJN JMJ JMU JNG JNH JNZ JSJ JUH JUZ JXA JZH KCA KGT KHG KHN KJH KJI KMG KOW KRL KRY KWE KWL LCX LDS LFQ LGZ LHK LHW LJG LLB LLF LLV LNJ LNL LPF LSG LUM LXA LYA LYG LYI LZG LZH LZO LZY MDG MIG MXZ NAO NBS NDG NGB NGQ NKG NLH NLT NNG NNY NTG NZH NZL OHE PEK PKX PVG PZI QSZ RHT RIZ RKZ RLK RQA RUG SHA SHE SHF SHS SIA SJW SQD SQJ SWA SXJ SYM SYX SZH SZV SZX TAO TCG TCZ TEN TFU TGO THQ TLQ TNA TNH TSN TVS TWC TXN TYN UCB URC UYN WDS WEF WEH WGN WHA WHN WMT WNH WNZ WSK WUA WUH WUS WUT WUX WUZ WXN XAI XEN XFN XIC XIL XIY XMN XNN XUZ YBP YCU YIC YIE YIH YIN YIW YKH YLX YNJ YNT YNZ YSQ YTW YTY YUA YUS YYA YZY ZAT ZFL ZHA ZHY ZQZ ZUH ZYI ZZH",
  "Christmas Island|XCH",
  "Cocos (Keeling) Islands|CCK",
  "Colombia|ADZ API APO AUC AXM BAQ BGA BOG BSC BUN CAQ CLO CRC CTG CUC CVE CZU EBG EJA ELB EOH EYP FLA GIR GPI IBE IPI LCR LET LMC LPD LQM MCJ MDE MGN MQU MTR MVP MZL NQU NVA OCV PAL PCR PDA PEI PPN PSO PTX PUU PVA PZA RCH RVE SJE SMR SVI TCD TCO TLU TME TQS UIB ULQ VUP VVC",
  "Comoros|AJN HAH NWA",
  "Congo (Brazzaville)|BZV DIS FTX OLL OUE PNR",
  "Congo (Kinshasa)|BDT BKY BNB BUX BZU FBM FDU FIH FKI FMI GMA GOM INO IRP KGA KKW KMN KND KWZ LIQ MDK MJM NLO PFR",
  "Cook Islands|AIT AIU MHX MOI MUK RAR",
  "Costa Rica|BAI BCL FON GLF GPL LIO LIR LSL NOB OTR PJM PMZ SJO SYQ UPL XQP",
  "Cote d'Ivoire|ABJ ASK BYK DJO HGO MJC SPY",
  "Croatia|BWK DBV OSI PUY RJK SPU ZAD ZAG",
  "Cuba|AVI BCA BYM CCC CFG CMW CYO GAO GER HAV HOG MOA MZO NBW SCU SNJ SNU SZJ TND UPB VRA VRO VTU",
  "Cura\xE7ao|CUR",
  "Cyprus|AKT ECN GEC LCA PFO",
  "Czech Republic|BRQ JCL KLV OSR PED PRG PRV UHE VOD",
  "Denmark|AAL AAR BLL BYR CNL CPH EBJ KRP MRW ODE RKE RNN SGD SKS SQW STA TED",
  "Djibouti|JIB",
  "Dominica|DCF DOM",
  "Dominican Republic|AZS BRX CBJ JBQ LRM POP PUJ SDQ STI",
  "East Timor|BCH DIL OEC UAI",
  "Ecuador|ATF CUE ESM ETR GPS GYE IBB LOH LTX MEC MRR OCC PVO SCY SNC TNW TPC TUA UIO XMS",
  "Egypt|AAC ABS ASW ATZ CAI CCE DBB EES EGH HBE HMB HRG LXR MUH PSD RDL RMF SKV SPX SSH TCP",
  "El Salvador|ILS SAL",
  "Equatorial Guinea|BSG GEM NBN OCS SSG",
  "Eritrea|ASA ASM MSW",
  "Estonia|CHE EPU KDL TAY TLL URE",
  "Ethiopia|ABK ADD AMH ASO AWA AXU BCO BJR DBM DEM DIR DSE GDE GDQ GMB HIL HUE JIJ JIM MQX MTF QHR SHC SZE TIE",
  "Falkland Islands|MPN PSY",
  "Faroe Islands|FAE",
  "Fiji|ICI KDV KXF LBS LEV LKB MFJ MNF NAN NGI PTF RTA SUV SVU TVU VBV YAS",
  "Finland|ENF HEL IVL JOE JYV KAJ KAO KAU KEM KEV KHJ KOK KTQ KTT KUO LPP MHQ MIK OUL POR RVN SJY SOT SVL TKU TMP UTI VAA VRK YLI",
  "France|AGF AJA ANE ANG AUF AUR AVN BES BIA BIQ BOD BOU BSL BVA BVE BZR CCF CDG CEQ CER CFE CFR CHR CLY CMF CMR CNG CQF CSF CTT DCM DIJ DLE DNR DOL EBU EDM EGC ENC EPL ETZ EVX FNI FSC GFR GNB HZB LAI LBG LBI LBY LDE LDV LEH LIG LIL LME LPY LRH LRT LTQ LTT LVA LYN LYS MCU MEN MPL MRS MXN NCE NCY NIT NTE NVS OBS ORY OUI PGF PGX PIS POX PUF RCO RDZ RNE RNS RYN SBK SNR SOZ SXB SYT TLN TLS TNF TUF UIP URO VAF VHY VIY VNE XCR ZAO",
  "French Guiana|CAY LDX MPY OYP",
  "French Polynesia|AAA AHE APK AUQ AXR BOB FAV FGU FHZ GMR HHZ HOI HUH KHZ KKR MAU MKP MOZ MVT NAU NHV NIU PKP PPT REA RFP RGI RMT RRR RUR RVV TIH TKP TKV TKX TUB UAH UAP XMH",
  "Gabon|BMM GAX KOU LBQ LBV MJL MKU MVB OKN OMB OYE POG",
  "Gambia|BJL",
  "Georgia|BUS KUT SUI TBS",
  "Germany|AGB AGE AOC BER BFE BMK BMR BRE BWE BYU CGN DRS DTM DUS EIB EME ERF FCN FDH FKB FMM FMO FNB FRA FRZ GKE GWT HAJ HAM HDF HEI HGL HHN HOQ IGS JUI KEL KSF LBC LEJ LHA MGL MHG MUC NOD NRD NRN NUE OBF PAD RLG RMS SCN SGE SPM STR WBG WIE XFW",
  "Ghana|ACC KMS NYI TKD TML",
  "Gibraltar|GIB",
  "Greece|AOK ATH AXD CFU CHQ EFL GPA HER IOA JIK JKH JKL JMK JNX JSH JSI JSY JTR JTY KGS KIT KLX KSJ KSO KVA KZI KZS LRS LXS MJT MLO PAS PVK PYR RHO SKG SKU SMI VOL ZTH",
  "Greenland|AGM AOQ CNP GOH IKE IOQ IOT IUI JAV JCH JEG JFR JGO JGR JHS JJU JNN JNS JQA JSU JUK JUU JUV KGQ KUS KUZ LLU NAQ NIQ OBY PQT QCU QFG QFI QFN QFX QGQ QJE QJH QJI QOQ QPW QRY QUV QUW SAE SFJ SGG SRK SVR THU TQA TQI UAK UMD XEQ XIQ",
  "Grenada|CRU GND",
  "Guadeloupe|BBR DSD GBJ PTP SFC",
  "Guam|GUM UAM",
  "Guatemala|AAZ CBV FRS GSJ GUA HUG PBR RER RUV",
  "Guernsey|ACI GCI",
  "Guinea|CKY",
  "Guinea-Bissau|OXB",
  "Guyana|GEO KAI LTM OGL",
  "Haiti|CAP CYA JAK JEE PAP PAX",
  "Honduras|GJA LCE PEU RTB SAP TEA TGU TJI UII XPL",
  "Hong Kong|HHP HKG",
  "Hungary|BUD DEB PEV SOB",
  "Iceland|AEY BIU EGS GRY HFN HZK IFJ KEF MVA RKV SIJ THO VEY VPN",
  "India|AGR AGX AHA AIP AJL AKD AMD ATQ AVR AYJ BBI BDQ BEK BEP BHJ BHO BHU BKB BLR BOM BPM BUP CBD CCJ CCU CDP CJB CNN COK DBD DBR DED DEL DGH DHM DIB DIU DMU DXN GAU GAY GBI GDB GOI GOP GOX GWL HBX HDO HGI HJR HSR HSS HWR HYD IDR IMF ISK IXA IXB IXC IXD IXE IXG IXH IXI IXJ IXK IXL IXM IXP IXR IXS IXU IXV IXW IXX IXY IXZ JAI JDH JGA JGB JLG JLR JRG JRH JSA KBK KJB KLH KNU KQH KTU KUU LKO LTU LUH MAA MYQ MZS MZU NAG NDC NMB NMI PAB PAT PBD PGH PNQ PNY PUT RAJ RDP REW RJA RPR RQY RRK RTC SAG SDW SHL SSE STV SXR SXV TCR TEZ TIR TRV TRZ UDR UKE VGA VNS VSV VTZ ZER",
  "Indonesia|AAP ABU AEG AMQ ARD BDJ BDO BEJ BIK BKS BMU BPN BTH BTJ BTW BUI BUU BWX BXB BXT CGK CJN CXP DEX DHX DJB DJJ DPS DTB DTD DUM ENE FKQ FLZ FSH GNS GTO HLP HMS IVD JBB JIO JOG KBU KDI KJT KLP KNG KNO KOE KRC KSR KTG KWB KXB LBJ LBW LKA LKI LKM LLO LNU LOP LPU LSR LSW LSX LUV LUW MDC MEQ MES MKQ MKW MLG MOF MOH MPC NAH NAM NBX NPO NTX OJU OKL OTI PDG PDO PGK PKN PKU PKY PLM PLW PNK PSJ PSU RGT RJM RKI RTG RTI SMQ SOC SOQ SQG SRG SUB SWQ SXK TBM TIM TJG TJQ TJS TKG TLI TMC TMH TNJ TRK TRT TTE TXE UGU UOL UPG WGP WMX WNI YIA ZRI",
  "Iran|ABD ACZ ADU AEU AFZ AKW AWZ AZD BDH BJB BND BUZ BXR CKT CQD DEF FAZ GBT GCH GSM GZW HDM IFN IHR IIL IKA IMQ JSK JWN JYR KER KHD KHK KIH KKS KNR KSH LFM LRR LVP MHD MRX NSH NUJ OMH PFQ PGU PYK QMJ RAS RJN RZR SDG SNX SRY SXI SYJ SYZ TBZ TCX THR XBJ YES ZAH ZBR",
  "Iraq|BGW BSR EBL IQA ISU KIK NJF OSM RQW TQD XNH",
  "Ireland|CFN DUB IIA INQ IOR KIR NNR NOC ORK SNN SXL WAT",
  "Isle of Man|IOM",
  "Israel|ETM HFA MTZ RPN TLV VTM",
  "Italy|AHO AOI AOT AVB BDS BGY BLQ BRI BZO CAG CIA CIY CRV CTA CUF DCI EBA FCO FLR FOG FRL GOA GRS LCC LIN LMP MXP NAP OLB PEG PMF PMO PNL PSA PSR QSR REG RMI SUF TAR TPS TQR TRN TRS TSF VBS VCE VRN",
  "Jamaica|KIN KTP MBJ OCJ POT",
  "Japan|AGJ AKJ AOJ ASJ AXJ AXT CTS DNA FKJ FKS FSZ FUJ FUK GAJ HAC HHE HIJ HKD HNA HND HSG IBR IEJ IKI ISG ITM IWJ IWK IWO IZO KCZ KIJ KIX KKJ KKX KMI KMJ KMQ KOJ KTD KUH KUM MBE MMB MMD MMJ MMY MSJ MYE MYJ NGO NGS NJA NKM NRT NTQ OBO OGN OIM OIR OIT OKA OKD OKE OKI OKJ OKO ONJ QGU RIS RNJ SDJ SDS SHB SHI SHM SYO TAK TJH TKN TKS TNE TOY TRA TSJ TTJ UBJ UEO UKB WKJ YGJ",
  "Jersey|JER",
  "Jordan|ADJ AMM AQJ",
  "Kazakhstan|AKX ALA BXH BXY CIT DMB DZN EKB GUW HSA KGF KOV KSN KZO NQZ PLX PPK PWQ SCO SZI TDK UKK URA USJ UZR",
  "Kenya|ASV EDL JJM KIS KTL KWY LAU LKG LOK MBA MRE MYD NBO NUU NYK WIL WJR",
  "Kiribati|AAK BBG CIS CXI TBF TRW",
  "Kosovo|PRN",
  "Kuwait|KWI XIJ",
  "Kyrgyzstan|BSZ IKG IKU OSS",
  "Laos|BOR LPQ LXG NEU ODY PKZ VTE XKH ZVK",
  "Latvia|LPX RIX",
  "Lebanon|BEY KYE",
  "Lesotho|MSU",
  "Liberia|MLW ROB SNI",
  "Libya|AKF BCQ BEN GHT LAQ LMQ LTD MJI MRA SEB SRX",
  "Lithuania|KUN PLQ PNV SQQ VNO",
  "Luxembourg|LUX",
  "Macau|MFM",
  "Macedonia|OHD SKP",
  "Madagascar|ANM BPY DIE DWB FTU HVA MJN MNJ MOQ MXM NOS SMS SVB TLE TMM TNR TTS VOH WAI WFI WMN WMR WTA WVK ZVA ZWA",
  "Malawi|BLZ DWA KGJ LLW ZZU",
  "Malaysia|AOR BBN BKI BKM BTU BWH IPH JHB KBR KCH KTE KUA KUD KUL LBP LBU LDU LGK LGL LMN LWY MKM MKZ MUR MYY MZV ODN PEN PKG SBW SDK SZB TGG TMG TOD TWU",
  "Maldives|DRV FMT FND GAN GKK HAQ HDK HRF KDM KDO MLE NMF RUL TMF VAM",
  "Mali|BKO GAQ KYS MZI TOM",
  "Malta|GZM MLA",
  "Marshall Islands|AUL EJT ENT JEJ KIO KWA LIK MAJ MIJ MJE RNP UIT UJE UTK WTE WTO",
  "Martinique|FDF",
  "Mauritania|ATR NDB NKC OUZ",
  "Mauritius|MRU RRG",
  "Mayotte|DZA",
  "Mexico|ACA ACN AGU BJX CEN CJS CLQ CME CPE CSW CTM CUA CUL CUN CUU CVJ CVM CYW CZM DGO ESE GDL GUB GYM HMO HUX IZT JAL LAP LMM LOV LTO LZC MAM MEX MID MLM MTT MTY MXL MZT NLD NLU NOG NTR OAX PAZ PBC PDS PPE PVR PXM QRO REX SJD SLP SLW SRL TAM TAP TGZ TIJ TLC TPQ TQO TRC UPN VER VSA ZCL ZIH ZLO",
  "Micronesia|KSA PNI TKK YAP",
  "Moldova|BZY RMO",
  "Monaco|MCM",
  "Mongolia|AVK BYN COQ DLZ HVD LTI MXV MXW UBN UGA ULG ULN ULO ULZ UUN",
  "Montenegro|TGD TIV",
  "Montserrat|MNI",
  "Morocco|AGA AHU BEM CMN ERH ESU FEZ MEK NDR NNA OUD OZG OZZ RAK RBA TNG TTA TTU UAR",
  "Mozambique|APL BCW BEW BZB IBL INH MNC MPM MUD MZB POL TET UEL VJB VNX VPY VXC",
  "Namibia|ADI ERS GFY HAL KMP LUD MPA NDU OMD OND TSB WDH WVB",
  "Nauru|INU",
  "Nepal|BDP BHR BIR BWA DOP IMK JKR JMO JUM KEP KTM LUA PHH PKR SIF SIH SKH TMI TPJ",
  "Netherlands|AMS DHR EIN ENS GLZ GRQ LEY LWR MST RTM UDE WOE",
  "New Caledonia|BMY GEA ILP KNQ KOC LIF MEE NOU TGJ TOU UVE",
  "New Zealand|AKL ALR AMZ BHE CHC CHT DUD GBZ GIS GTN HKK HLZ IVC KAT KKE MON MRO NPE NPL NSN OHA PCN PMR PPQ ROT TEU TIU TRG TUO TWZ WAG WHK WIR WKA WLG WRE WSZ ZQN",
  "Nicaragua|BEF MGA PUZ RNI",
  "Niger|AJY MFQ NIM THZ ZND",
  "Nigeria|ABB ABV AKR BCU BNI CBQ DKA ENU GMO IBA ILR JOS KAD KAN LOS MDI MIU MXJ PHC PHG QOW QRW QUO SKO YOL ZAR",
  "Niue|IUE",
  "Norfolk Island|NLK",
  "North Korea|DSO FNJ RGO WOS",
  "Northern Mariana Islands|ROP SPN TIQ",
  "Norway|AES ALF ANX BDU BGO BJF BNN BOO BVG EVE FDE FRO HAA HAU HFT HOV HVG KKN KRS KSU LKL LKN LYR MEH MJF MOL MQN NTB OLA OSL OSY RET RRS RVK SDN SKN SOG SOJ SRP SSJ SVG SVJ TOS TRD TRF VAW VDS VRY",
  "Oman|DQM KHS MCT MNH MSH OHS SLL TTH",
  "Pakistan|ATG BHV CJL DBA DEA DSK GIL GWD HDD ISB JAG KDD KDU KHI LHE LYP MFG MJD MUX MWD PEW PJG PSI PZH RAZ RYK SDT SGI SKT SKZ SUL SYW TUK UET WNS XJM",
  "Palau|ROR",
  "Panama|BFQ BLB BOC CHX CTD DAV ONX OTD PAC PDM PTY RIH SYP",
  "Papua New Guinea|BOT BUA CMU DAU GKA GMI GUR HGU HKN KIE KMA KRI KVG LAE LMY LNV LSA MAG MAS MDU MIS MXH OBX OPU PNP POM RAB TBG TDS TFI TIZ TPI UNG VAI VMU WBM WWK",
  "Paraguay|AGT ASU AYO CIO ENO ESG PIL PJC VMI",
  "Peru|ANS AQP ATA AYP AYX CHH CHM CIX CJA CUZ HUU IBP ILQ IQT JAE JAU JJI JUL LIM NZC PCL PEM PIO PIU RIJ TBP TCQ TPP TRU TYL YMS",
  "Philippines|AAV BAG BCD BPH BQA BSI BSO BXU CBO CEB CGM CGY CRK CRM CYP CYU CYZ DGT DPL DRP DTE DVO ENI EUQ GES IAO ILO JOL KLO LAO LBX LLC MBO MBT MNL MPH MRQ MXI OMC OZC PAG PPS RXS SFE SFS SGL SJI SUG SWL TAC TAG TBH TDG TUG TWT USU VRC WNP ZAM",
  "Poland|BZG GDN IEG KRK KTW LCJ LUZ POZ RDO RZE SZY SZZ WAW WMI WRO",
  "Portugal|BGC BYJ CAT CVU FAO FLW FNC GRW HOR LIS OPO PDL PIX PRM PXO SJZ SMA TER VRL VSE",
  "Puerto Rico|ARE BQN CPX MAZ NRR PSE SIG SJU VQS",
  "Qatar|DIA DOH XJD",
  "Reunion|RUN ZSE",
  "Romania|ARW BAY BBU BCM CLJ CND CRA CSB GHV IAS OMR OTP SBZ SCV SUJ TCE TGM TSR",
  "Russia|AAQ ABA ACS AER AMV ARH ASF BAX BGN BKA BQG BQJ BQS BTK BVJ BWO BZK CEE CEK CKH CKL CSH CSY CYX DEE DKS DLR DME DPT DYR EGO EIE EIK EKS ESL EYK EZV GDX GDZ GOJ GOY GRV GSV GVN GYG HMA HTA HTG IAA IAR IGT IJK IKS IKT INA ITU IWA JOK KCY KEJ KGD KGP KHV KJA KLD KLF KMW KPW KRO KRR KSZ KUF KVK KVM KVX KXK KYZ KZN LDG LED LNX LPK MCX MJY MJZ MMK MQF MQJ MRV NAL NBC NER NFG NGK NJC NLI NNM NOI NOJ NOZ NSK NUX NYA NYM NZG ODO OGZ OHO OLZ OMS OSW OVB OVS PEE PES PEX PEZ PKC PKV PVS PWE PYJ REN RGK RMZ ROV RYB SBT SCW SEK SES SGC SKX SLY STW SUK SUY SVO SVX SWT SWV SYS TBW TGK TGP THX TJM TKM TLY TOF UCT UFA UKG UKX ULK ULV ULY UMS URJ URS USK USR UTS UUA UUD UUS VAQ VEO VGD VHV VKO VKT VKV VLU VOG VOZ VUS VVO VYI YKS ZIA ZIX ZKP",
  "Rwanda|GYI KGL KME",
  "Saint Barth\xE9lemy|SBH",
  "Saint Helena|ASI HLE",
  "Saint Kitts and Nevis|NEV SKB",
  "Saint Lucia|SLU UVF",
  "Saint Martin|SFG",
  "Saint Pierre and Miquelon|FSP MQC",
  "Saint Vincent and the Grenadines|BQU CIW MQS SVD UNI",
  "Samoa|APW",
  "Sao Tome and Principe|PCP TMS",
  "Saudi Arabia|ABT AHB AJF AKH AQI BHH DHA DMM DWD EAM EJH ELQ GIZ HAS HOF JED KMC KMX MED NUM RAE RAH RSI RUH SHW TIF TUI TUU ULH URY WAE YNB",
  "Senegal|BXE CSK DKR DSS KGG KLC MAX TUD XLS ZIG",
  "Serbia|BEG BJY INI KVO UZC",
  "Seychelles|PRI SEZ",
  "Sierra Leone|FNA KBS KEN WYE",
  "Singapore|QPG SIN TGA XSP",
  "Sint Maarten|SXM",
  "Slovakia|BTS ILZ KSC PZY SLD TAT",
  "Slovenia|LJU MBX POW",
  "Solomon Islands|AKS BAS BNY CHY FRE GTA GZO HIR IRA KGE MHM MNY MUA NNB RBV RNL RUS SCZ VAO XYA",
  "Somalia|BBO BLW BSA GGR GLK HGA KMU MGQ",
  "South Africa|AAM AGZ ALJ BFN BIY CPT DUR ELS FCB GCJ GRJ HDS HLA HRS JNB JOH KIM KLZ KMH KXE LAY LMR LTA MBD MGH MQP MZQ NCS NTY OUH PBZ PCF PHW PLZ PRY PTG PZB QRA RCB ROD SBU SDB SIS SZK ULD UTN UTT UTW VIR VRE VRU WKF ZEC",
  "South Korea|CJJ CJU GMP HIN ICN JDG JWO KAG KPO KUV KWJ MWX OSN PUS RSU SSN SWU TAE USN WJU YEC YNY",
  "South Sudan|JUB MAK WUU",
  "Spain|ABC ACE AGP ALC BCN BIO BJZ CDT CQM EAS FUE GMZ GRO GRX IBZ ILD JCU LCG LEI LEN LEU LPA MAD MAH MLN ODB OVD OZP PMI PNA REU RGS RJL RMU ROZ SCQ SDR SLM SPC SVQ TEV TFN TFS TOJ VDE VGO VIT VLC VLL XRY ZAZ",
  "Sri Lanka|ACJ ADP BJT BTC CMB DWO HBT HIM HRI JAF KCT KDZ RML TRR TTW",
  "Sudan|DOG EBD ELF KRT KSL MWE PZU UYL",
  "Suriname|AGI DRJ EAX MOJ ORG PBM",
  "Swaziland|MTS SHO",
  "Sweden|AGH AJR ARN BLE BMA EKT EVG GEV GOT GSE GVX HAD HFS HMV JKG KID KLR KRF KRN KSD KSK KVB LLA LPI LYC MMX MXX NRK NYO OER ORB OSD PJA RNB SCR SDL SFT SOO SQO THN TYF UME VBY VHM VST VXO",
  "Switzerland|ACH BRN EML GVA LUG SIR SMV VIP ZRH",
  "Syria|ALP DAM DEZ KAC LTK PMS",
  "Taiwan|CYI HCN HSZ HUN KHH KNH KYD LZN MFK MZG RMQ TNN TPE TSA TTT",
  "Tajikistan|DYU KQT LBD TJU",
  "Tanzania|ARK BKZ DAR DOD IRI JRO LKY MBI MFA MUZ MWZ MYW PMA SEU SHY TBO TGT TKQ ZNZ",
  "Thailand|BFV BKK BTZ CEI CJM CNX DMK HDY HGN HHQ HKT KBV KDT KKC KKM KOP LOE LPT MAQ NAK NAW NNT NST PAN PHS PHY PRH PXR ROI SGZ SNO TDX THS TKH TKT TST UBP UNN URT USM UTH UTP",
  "Togo|LFW LRL",
  "Tonga|EUA HPA NTT TBU VAV",
  "Trinidad and Tobago|POS TAB",
  "Tunisia|DJE EBM GAE GAF MIR NBE SFA TBJ TOE TUN",
  "Turkey|ADB ADF AFY AJI ANK AOE ASR AYT BAL BDM BGG BJV BZI CKZ COV DIY DLM DNZ EDO ERC ERZ ESB ESK EZS GNY GZP GZT HTY IGD IGL ISE ISL IST KCM KCO KFS KSY KYA KZR MLX MQM MSR MZH NAV NKT NOP OGU ONQ RZV SAW SXZ SZF TEQ TJK TZX UAB USQ VAN VAS YEI YKO",
  "Turkmenistan|ASB BKN CRZ KRW MYP TAZ",
  "Turks and Caicos Islands|GDT NCA PLS SLX XSC",
  "Tuvalu|FUN",
  "Uganda|EBB KHX KXO RUA SRT ULU",
  "Ukraine|CKC CWC DNK ERD HMJ HRK IEV IFO KBP KHE KWG LWO MPW NLV ODS OZH PLV RWN SIP UDJ UKS VIN ZTR",
  "United Arab Emirates|AAN AUH AZI DHF DWC DXB FJR NHD RKT SHJ XSB ZDY",
  "United Kingdom|ABZ ADX BBS BEB BEQ BEX BFS BHD BHX BLK BOH BQH BRR BRS BWF BZZ CAL CAX CBG CEG COL CSA CWL DND EDI EMA ENK EOI ESH EXT FAB FFD FIE FOA GLA GLO HAW HUY ILY INV ISC KNF KOI LBA LCY LDY LEQ LGW LHR LKZ LMO LPL LSI LTN LWK LYX MAN MHZ MME NCL NDY NHT NQT NQY NRL NWI OBN ODH OXF PIK PPW PZE QCY SEN SOU SOY STN SWS SYY TRE VLY WIC WRT WRY WTN YEO",
  "United States|ABE ABI ABL ABQ ABR ABY ACK ACT ACV ACY ADK ADQ ADT ADW AET AEX AFW AGC AGN AGS AHN AIA AIN AKB AKC AKI AKK AKN AKP ALB ALI ALM ALN ALO ALS ALW ALZ AMA ANB ANC AND ANI ANN ANV AOO AOS APA APF APG APN ARA ARC ART ASE AST ATK ATL ATT ATW ATY AUG AUK AUS AUW AVL AVP AXN AZA AZO BAB BAD BAF BBD BCE BCT BDE BDL BDR BED BET BFD BFF BFI BFK BFL BFM BFP BGM BGR BHB BHM BID BIF BIG BIH BIL BIS BIX BJC BJI BKC BKE BKF BKG BKH BKL BKW BLD BLF BLH BLI BLV BMG BMI BNA BNO BOI BOS BPI BPT BQK BRD BRL BRO BRW BTI BTL BTM BTR BTT BTV BUF BUR BVY BWG BWI BYH BYI BYS BYW BZN CAE CAK CAR CBM CCR CCY CDB CDC CDR CDS CDV CEC CEF CEM CEW CEZ CGA CGF CGI CHA CHO CHS CHU CID CIK CIU CKB CKD CKX CLD CLE CLL CLM CLP CLT CLU CMH CMI CMX CNM CNU CNY COD COE COF CON COS COU CPR CRE CRG CRP CRW CSG CSN CSV CTB CUB CVG CVN CVO CVS CWA CWS CXO CYF CYM CYS CYT CZF DAA DAB DAG DAL DAN DAY DBQ DCA DDC DEC DEN DET DFW DHB DHN DHT DIK DIO DJT DLF DLG DLH DLS DMA DMN DNL DOV DPA DRA DRG DRI DRO DRT DSI DSM DTR DTW DUA DUG DUJ DUT DVL DXR DYS EAA EAR EAT EAU ECG ECP EDA EDF EDW EED EEK EEN EFD EGE EGI EGX EHM EIL EKA EKN EKO ELD ELI ELM ELP ELV ELY EMK ENA END ENN ENV ENW ERI ESC ESD ESF EUG EVV EVW EWB EWN EWR EXI EYW FAF FAI FAR FAT FAY FBG FBK FBS FCA FCS FDY FFO FHU FKL FLG FLL FLO FME FMN FMY FNL FNR FNT FOD FOE FPR FRD FRG FRI FSD FSI FSM FST FTK FTW FTY FWA FWH FXE FYU FYV GAL GAM GCC GCK GCN GDV GEG GFK GFL GGG GGW GJT GKN GLD GLH GLS GLV GMU GNU GNV GON GPT GRB GRF GRI GRK GRR GSB GSO GSP GST GTF GTR GUC GUP GUS GUY GWO GYY HBG HBR HCR HDN HFD HGR HHH HHR HIB HIF HII HIO HKY HLG HLN HMN HNH HNL HNM HNS HOB HOM HON HOP HOT HOU HPB HPN HQM HRL HRO HSL HST HSV HTS HTV HUA HUF HUL HUS HUT HVN HVR HWO HYA HYG HYL HYR HYS IAB IAD IAG IAH IAN ICT IDA IFP IGG IGM IKK IKO ILG ILI ILM ILN IMT IND INK INL INT INW IPL IPT IRC IRK ISM ISO ISP ITH ITO IWD JAC JAN JAX JBR JCT JFK JFN JHM JHW JLN JMS JNU JRA JRF JST JXN KAE KAL KBC KCC KCG KCQ KEB KEH KFP KGK KGX KKA KKB KKH KKI KLG KLN KLS KLW KMO KMY KNK KNW KOA KOT KOY KOZ KPB KPC KPN KPR KPV KPY KQA KSM KTB KTN KTS KUK KVC KVL KWK KWN KWP KWT KXA KYK KYU KZB LAA LAF LAL LAN LAR LAS LAW LAX LBB LBE LBF LBL LBT LCH LCK LEB LEE LEX LFI LFK LFT LGA LGB LGU LIH LIT LJN LKE LMA LMT LND LNK LNS LNY LOL LOU LOZ LPS LRD LRF LRU LSE LSF LSV LTS LUF LUK LUP LUR LVM LVS LWB LWM LWS LWT LYH LYU MAF MBG MBL MBS MCB MCC MCE MCF MCG MCI MCK MCN MCO MCW MDH MDT MDW MEI MEM MER MFD MFE MFH MFR MGC MGE MGM MGW MHK MHR MHT MHV MIA MIB MIE MIV MKC MKE MKG MKK MKL MLB MLC MLI MLL MLS MLU MLY MMH MMT MMU MNT MNZ MOB MOD MOT MOU MPV MQT MQY MRB MRI MRY MSL MSN MSO MSP MSS MSY MTC MTH MTJ MTM MTN MTP MUE MUI MUO MVY MWA MWH MWL MXF MYK MYL MYR MYU MYV NBG NCN NCO NEL NEW NFL NGF NGP NGU NHK NHZ NIB NIP NJK NKI NKX NLC NLG NME NPA NPT NQA NQI NQX NRB NSE NTD NTU NUI NUL NUP NUQ NUW NYG NYS NZY OAJ OAK OBU OCA OCE OCN OFF OFK OGB OGD OGG OGS OKC OLF OLH OLM OLS OLU OMA OME ONO ONP ONT OOK OPF ORD ORF ORH ORI ORL ORT ORV OSH OSU OTH OTM OTS OTZ OWB OWD OXR OZR PAE PAH PAM PAO PAQ PBF PBG PDB PDK PDT PDX PEC PGA PGD PGM PGV PHF PHL PHO PHX PIA PIB PIE PIH PIP PIR PIT PIZ PKA PKB PLN PMD PNC PNE PNS PNX POB POE POU PPV PQI PQS PRB PRC PRX PSC PSG PSM PSP PTA PTD PTH PTK PTU PUB PUW PVD PVU PWK PWM PWT PWY RAL RAP RBL RBY RCA RCE RDD RDG RDM RDR RDU RDV RFD RHI RIC RIL RIV RIW RKD RKS RME RMG RMP RND RNH RNO ROA ROC ROW RSH RSJ RSL RST RSW RUI RUT RVS RWF RWI RWL SAC SAF SAN SAT SAV SBA SBD SBN SBP SBY SCC SCE SCH SCK SCM SDF SDM SDP SDY SEA SFB SFF SFO SGF SGH SGR SGU SGY SHD SHG SHH SHR SHV SIT SJC SJT SKA SKF SKK SLC SLE SLK SLN SLQ SME SMF SMK SMN SMO SMX SNA SNP SNS SNY SOV SOW SPI SPS SQL SRQ SRV SSC SSF SSI SSW STC STG STJ STL STP STS SUN SUS SUU SUX SVA SVC SVN SVS SVW SWD SWF SWO SXP SXQ SYA SYB SYR SZL TAL TBN TCC TCL TCM TCS TCT TEB TEK TEX TIK TIW TIX TKA TKE TKF TKJ TLA TLH TLJ TLT TMB TNC TNK TOG TOI TOL TOP TPA TPH TPL TRI TRM TSM TSS TTD TTN TUL TUP TUS TVC TVF TVL TWA TWF TXK TYR TYS UGI UIN UKI UNK UOX USA UST UTO VAD VAK VBG VCT VDZ VEE VEL VGT VIS VLD VNY VOK VPS VPZ VQQ VRB VTN WAA WBB WBQ WDN WFB WHD WJF WKK WLK WMC WMH WMO WNA WRB WRG WRI WRL WSN WST WSX WTK WTL WWA WWD WWP WWR WWT WYS XNA XWA YAK YIP YKM YKN YNG YUM ZZV",
  "United States Minor Outlying Islands|AWK MDY",
  "Uruguay|DZO MVD PDP PDU RVY STY",
  "Uzbekistan|AZN BHK FEG KSQ NCU NMA NVI OMN SKD TAS TMJ TVT UGC",
  "Vanuatu|CCV FTA LNB LNE LOD LPM NUS OLJ PBJ SLH SON SSR TAH TGH VLI VLS WLH ZGU",
  "Venezuela|AAO AGV BLA BNS BRM CAJ CBL CCS CLZ CUM CUP CXA CZE EOR EOZ GDO GUI GUQ ICC LFR LRV LSP MAR MRD MUN MYC PBL PMV PTM PYH PZO SCI SFD SNF SNV SOM STB STD SVZ TMO TUV VDP VIG VLN VLV",
  "Vietnam|BMV CAH CXR DAD DIN DLI HAN HPH HUI LTH PQC PXU SGN TBB THD UIH VCA VCL VCS VDH VDO VII VKG",
  "Virgin Islands|SPB SSB STT STX",
  "Wallis and Futuna|FUT WLS",
  "Western Sahara|EUN SMW VIL",
  "Yemen|AAY ADE AXK GXF RIY SAH SCT TAI",
  "Zambia|CGJ KAA KIW LUN LVI MFU MNR NLA SLI UMB",
  "Zimbabwe|BFO BUQ GWE HRE HWN KAB MVZ VFA"
];
var index = null;
function countryOf(iata) {
  if (!index) {
    index = /* @__PURE__ */ new Map();
    LIST2.forEach((line, i) => {
      for (const code of line.slice(line.indexOf("|") + 1).split(" ")) index.set(code, i);
    });
  }
  return index.get(iata);
}
function countCountries(codes) {
  const seen = /* @__PURE__ */ new Set();
  for (const c of codes) {
    const k = countryOf(c);
    if (k !== void 0) seen.add(k);
  }
  return seen.size;
}

// src/profiles.ts
var MAX_BIO = 160;
var MAX_BIO_LINES = 4;
var PEOPLE_PAGE = 30;
var MAX_PEOPLE_PAGE = 50;
var GRID_PAGE = 24;
var MAX_GRID_PAGE = 48;
var MAX_PLACES = 300;
var SUGGESTIONS = 12;
var SUGGEST_ROUTES = 8;
var SUGGEST_PER_ROUTE = 20;
var SUGGEST_HOME = 20;
var SUGGEST_AIRPORT_ROWS = 100;
var ACTIVE_DAYS = 30;
var SUGGEST_CANDIDATES = 30;
var SUGGEST_CACHE_SECONDS = 600;
var POPULAR_CACHE_SECONDS = 300;
var PROFILE_LIMITS = {
  profileEditsPerHour: 20,
  profileEditsPerHourPerIp: 120
};
function profileLimits(env) {
  return configured(env, PROFILE_LIMITS);
}
function edgeCache2() {
  return typeof caches === "undefined" ? null : caches.default;
}
async function later2(ctx, work) {
  if (ctx) ctx.waitUntil(work.catch(() => void 0));
  else await work.catch(() => void 0);
}
async function handleProfiles(req, env, url, path, keyId, ip, now, ctx) {
  const m = req.method;
  const signer = { secret: env.FEED_SECRET ?? "", origin: url.origin, now };
  if (path === "/me/profile") {
    if (m !== "PUT") throw new HttpError(405, "method_not_allowed");
    const me = await viewerOf(env, keyId);
    if (!me) throw new HttpError(403, "no_account");
    if (me.status !== "active") throw new HttpError(403, "account_suspended");
    return editProfile(env, signer, me.account_id, await readJSON(req, 16384), ip, now);
  }
  if (m !== "GET") throw new HttpError(405, "method_not_allowed");
  const viewer = await activeViewer(env, keyId);
  if (path === "/profiles/suggested") return json({ accounts: await suggestions(env, signer, url, viewer, ctx) });
  const r = /^\/profiles\/([^/]+)(?:\/(posts|followers|following|places))?$/.exec(path);
  if (!r || !ID.test(r[1])) throw new HttpError(404, "not_found");
  const owner = r[1];
  switch (r[2]) {
    case void 0:
      return json({ profile: await getProfile(env, signer, owner, viewer) });
    case "posts":
      return json(await grid(env, signer, url, owner, viewer));
    case "followers":
    case "following":
      return json(await people(env, signer, url, owner, viewer, r[2]));
    default:
      return json(await places(env, owner, viewer));
  }
}
async function viewerOf(env, keyId) {
  return env.DB.prepare("SELECT a.account_id, a.status FROM account_keys k JOIN accounts a ON a.account_id = k.account_id WHERE k.key_id = ?1").bind(keyId).first();
}
async function activeViewer(env, keyId) {
  const a = await viewerOf(env, keyId);
  return a && a.status === "active" ? a.account_id : "";
}
var PROFILE_SELECT = `SELECT a.account_id, a.display_name, a.status, a.created_at, p.bio, p.home_airport, p.avatar_photo_id,
  ph.has_thumb AS avatar_has_thumb, p.is_private, p.posts_count, p.flights_count, p.followers_count, p.following_count,
  p.airports_count, p.routes_count, p.places_rev, p.countries_count, p.countries_rev
  FROM accounts a LEFT JOIN profiles p ON p.account_id = a.account_id LEFT JOIN photos ph ON ph.photo_id = p.avatar_photo_id
  WHERE a.account_id = ?1`;
var RELATION_SELECT = `SELECT
  EXISTS (SELECT 1 FROM follows WHERE follower = ?1 AND followee = ?2) AS following,
  EXISTS (SELECT 1 FROM follows WHERE follower = ?2 AND followee = ?1) AS follows_me,
  EXISTS (SELECT 1 FROM blocks WHERE blocker = ?1 AND blocked = ?2) AS blocked_by_me,
  EXISTS (SELECT 1 FROM blocks WHERE blocker = ?2 AND blocked = ?1) AS blocks_me`;
async function avatarJSON(s, photoId, hasThumb) {
  if (!photoId) return null;
  return {
    url: s.origin + await readPath(s.secret, photoId, "full", s.now),
    thumbURL: hasThumb ? s.origin + await readPath(s.secret, photoId, "thumb", s.now) : null
  };
}
function canSeeDetails(isPrivate, isMe, ownerFollowsViewer) {
  return !isPrivate || isMe || ownerFollowsViewer;
}
async function loadProfile(env, owner, viewer) {
  const none = { following: 0, follows_me: 0, blocked_by_me: 0, blocks_me: 0 };
  let row;
  let rel = none;
  if (viewer && viewer !== owner) {
    const [p, r] = await env.DB.batch([env.DB.prepare(PROFILE_SELECT).bind(owner), env.DB.prepare(RELATION_SELECT).bind(viewer, owner)]);
    row = p.results[0] ?? null;
    rel = r.results[0] ?? none;
  } else {
    row = await env.DB.prepare(PROFILE_SELECT).bind(owner).first();
  }
  if (!row || row.status !== "active" || rel.blocks_me) throw new HttpError(404, "profile_not_found");
  const details = canSeeDetails(row.is_private === 1, viewer !== "" && viewer === owner, rel.follows_me === 1);
  return { row, rel, details };
}
async function countries(env, row) {
  const rev = row.places_rev ?? 0;
  if (row.countries_rev === rev) return row.countries_count ?? 0;
  const codes = await env.DB.prepare("SELECT code FROM profile_places WHERE account_id = ?1 AND kind = 'a' LIMIT 2000").bind(row.account_id).all();
  const n = countCountries(codes.results.map((c) => c.code));
  await env.DB.prepare("UPDATE profiles SET countries_count = ?2, countries_rev = ?3 WHERE account_id = ?1 AND places_rev = ?3").bind(row.account_id, n, rev).run();
  return n;
}
async function profileJSON(env, s, row, rel, details, viewer) {
  return {
    id: row.account_id,
    displayName: row.display_name,
    bio: row.bio ?? "",
    // Where someone is based is kept with the travel counts on a private profile.
    homeAirport: details ? row.home_airport ?? null : null,
    avatar: await avatarJSON(s, row.avatar_photo_id, row.avatar_has_thumb),
    isPrivate: row.is_private === 1,
    createdAt: row.created_at,
    stats: {
      posts: row.posts_count ?? 0,
      followers: row.followers_count ?? 0,
      following: row.following_count ?? 0,
      // Travel counts are null where a private profile keeps them to the people it follows.
      flights: details ? row.flights_count ?? 0 : null,
      airports: details ? row.airports_count ?? 0 : null,
      routes: details ? row.routes_count ?? 0 : null,
      countries: details ? await countries(env, row) : null
    },
    viewer: {
      isMe: viewer !== "" && viewer === row.account_id,
      following: rel.following === 1,
      followsMe: rel.follows_me === 1,
      blockedByMe: rel.blocked_by_me === 1,
      canSeeDetails: details
    }
  };
}
async function getProfile(env, s, owner, viewer) {
  const { row, rel, details } = await loadProfile(env, owner, viewer);
  return profileJSON(env, s, row, rel, details, viewer);
}
async function cleanBio(raw) {
  const t = cleanText(raw ?? "", MAX_BIO, true);
  if (t === null) throw new HttpError(400, "bad_bio");
  if (t.split("\n").length > MAX_BIO_LINES) throw new HttpError(400, "bad_bio");
  const check2 = await checkText(t);
  if (check2.blocked) throw new HttpError(400, "text_not_allowed");
  if (check2.hasLink) throw new HttpError(400, "links_not_allowed");
  return check2.text;
}
function cleanHomeAirport(raw) {
  if (raw == null || raw === "") return null;
  if (typeof raw !== "string") throw new HttpError(400, "bad_airport");
  const code = raw.trim().toUpperCase();
  if (!/^[A-Z]{3}$/.test(code) || !AIRPORT_CODES.has(code)) throw new HttpError(400, "bad_airport");
  return code;
}
function cleanAvatarPhotoId(raw) {
  if (raw == null || raw === "") return null;
  if (typeof raw !== "string" || !ID.test(raw)) throw new HttpError(400, "bad_avatar");
  return raw;
}
function cleanPrivate(raw) {
  if (typeof raw !== "boolean") throw new HttpError(400, "bad_private");
  return raw;
}
async function editProfile(env, s, accountId, body, ip, now) {
  const has = (k) => Object.prototype.hasOwnProperty.call(body, k);
  const name = has("displayName") ? await cleanName(body.displayName) : void 0;
  const bio = has("bio") ? await cleanBio(body.bio) : void 0;
  const home = has("homeAirport") ? cleanHomeAirport(body.homeAirport) : void 0;
  const avatar = has("avatarPhotoId") ? cleanAvatarPhotoId(body.avatarPhotoId) : void 0;
  const priv = has("isPrivate") ? cleanPrivate(body.isPrivate) : void 0;
  if (name === void 0 && bio === void 0 && home === void 0 && avatar === void 0 && priv === void 0) {
    throw new HttpError(400, "nothing_to_change");
  }
  let replaced = null;
  let newAvatar = false;
  if (avatar !== void 0) {
    const [cur, photo] = await env.DB.batch([
      env.DB.prepare("SELECT avatar_photo_id AS id FROM profiles WHERE account_id = ?1").bind(accountId),
      env.DB.prepare("SELECT owner, status FROM photos WHERE photo_id = ?1").bind(avatar ?? "")
    ]);
    const current2 = cur.results[0]?.id ?? null;
    const p = photo.results[0];
    if (avatar !== null && avatar !== current2 && (!p || p.owner !== accountId || p.status !== "uploaded")) throw new HttpError(400, "bad_avatar");
    if (current2 && current2 !== avatar) replaced = current2;
    newAvatar = avatar !== null && avatar !== current2;
  }
  const lim = profileLimits(env);
  await enforce(env.DB, now, [
    [`prof:${accountId}`, lim.profileEditsPerHour, 3600],
    [`prof:ip:${ip}`, lim.profileEditsPerHourPerIp, 3600]
  ]);
  const stmts = [
    env.DB.prepare(
      `INSERT INTO profiles (account_id, bio, home_airport, avatar_photo_id, is_private, updated_at)
       VALUES (?1, COALESCE(?2, ''), ?4, ?6, COALESCE(?8, 0), ?10)
       ON CONFLICT (account_id) DO UPDATE SET
         bio = CASE WHEN ?3 = 1 THEN ?2 ELSE bio END,
         home_airport = CASE WHEN ?5 = 1 THEN ?4 ELSE home_airport END,
         avatar_photo_id = CASE WHEN ?7 = 1 THEN ?6 ELSE avatar_photo_id END,
         is_private = CASE WHEN ?9 = 1 THEN ?8 ELSE is_private END,
         updated_at = ?10`
    ).bind(
      accountId,
      bio ?? null,
      bio === void 0 ? 0 : 1,
      home ?? null,
      home === void 0 ? 0 : 1,
      avatar ?? null,
      avatar === void 0 ? 0 : 1,
      priv === void 0 ? null : priv ? 1 : 0,
      priv === void 0 ? 0 : 1,
      Date.now()
    )
  ];
  if (name !== void 0) stmts.push(env.DB.prepare("UPDATE accounts SET display_name = ?2 WHERE account_id = ?1").bind(accountId, name));
  const attachAt = stmts.length;
  if (newAvatar) stmts.push(env.DB.prepare("UPDATE photos SET status = 'attached' WHERE photo_id = ?1 AND owner = ?2 RETURNING has_thumb").bind(avatar, accountId));
  const results = await env.DB.batch(stmts);
  if (replaced) await deletePhoto(env, replaced);
  if (newAvatar || bio !== void 0 && bio !== "") {
    const attached = newAvatar ? results[attachAt].results[0] : void 0;
    await enqueueProfileChecks(env, accountId, Boolean(attached?.has_thumb), now);
  }
  return json({ profile: await getProfile(env, s, accountId, accountId) });
}
function parsePeopleCursor(raw) {
  if (!raw) return null;
  const m = /^(\d{1,15})_([A-Za-z0-9_-]{22})$/.exec(raw);
  return m ? { t: Number(m[1]), id: m[2] } : null;
}
function pageSize(raw, normal, max) {
  const n = Math.floor(Number(raw ?? normal));
  return Number.isFinite(n) && n >= 1 ? Math.min(max, n) : normal;
}
var PERSON_COLUMNS = `x.account_id, x.display_name, p.bio, p.home_airport, p.avatar_photo_id, ph.has_thumb AS avatar_has_thumb,
  p.followers_count, p.posts_count, p.is_private`;
async function personJSON(s, r, viewer) {
  const firstLine = (r.bio ?? "").split("\n")[0];
  return {
    id: r.account_id,
    displayName: r.display_name,
    avatar: await avatarJSON(s, r.avatar_photo_id, r.avatar_has_thumb),
    bio: [...firstLine].length > 80 ? [...firstLine].slice(0, 79).join("") + "\u2026" : firstLine,
    // A private account's home airport shows on its own profile to the people it follows; a list row doesn't know
    // who that is, so it leaves it out for everyone but the account itself.
    homeAirport: r.is_private === 1 && r.account_id !== viewer ? null : r.home_airport ?? null,
    followers: r.followers_count ?? 0,
    posts: r.posts_count ?? 0,
    followedByMe: r.followed_by_me === 1,
    isMe: viewer !== "" && viewer === r.account_id
  };
}
function peopleQuery(kind, owner, viewer, cursor, n) {
  const side = kind === "followers" ? "followee" : "follower";
  const other = kind === "followers" ? "follower" : "followee";
  const params = [];
  const followed = viewer ? "EXISTS (SELECT 1 FROM follows v WHERE v.follower = ? AND v.followee = x.account_id)" : "0";
  if (viewer) params.push(viewer);
  let text = `SELECT f.created_at AS t, ${PERSON_COLUMNS}, ${followed} AS followed_by_me
    FROM follows f JOIN accounts x ON x.account_id = f.${other} LEFT JOIN profiles p ON p.account_id = x.account_id
    LEFT JOIN photos ph ON ph.photo_id = p.avatar_photo_id
    WHERE f.${side} = ? AND x.status = 'active'`;
  params.push(owner);
  if (cursor) {
    text += ` AND (f.created_at, f.${other}) < (?, ?)`;
    params.push(cursor.t, cursor.id);
  }
  if (viewer) {
    text += ` AND f.${other} NOT IN (SELECT blocked FROM blocks WHERE blocker = ?) AND f.${other} NOT IN (SELECT blocker FROM blocks WHERE blocked = ?)`;
    params.push(viewer, viewer);
  }
  text += ` ORDER BY f.created_at DESC, f.${other} DESC LIMIT ?`;
  params.push(n);
  return { text, params };
}
async function people(env, s, url, owner, viewer, kind) {
  const { rel, details } = await loadProfile(env, owner, viewer);
  const after = url.searchParams.get("after");
  const cursor = parsePeopleCursor(after);
  if (after && !cursor) throw new HttpError(400, "bad_cursor");
  const n = pageSize(url.searchParams.get("limit"), PEOPLE_PAGE, MAX_PEOPLE_PAGE);
  if (rel.blocked_by_me) return { accounts: [], next: null, hidden: false };
  if (!details) return { accounts: [], next: null, hidden: true };
  const q = peopleQuery(kind, owner, viewer, cursor, n);
  const rows = await env.DB.prepare(q.text).bind(...q.params).all();
  const last = rows.results[rows.results.length - 1];
  return {
    accounts: await Promise.all(rows.results.map((r) => personJSON(s, r, viewer))),
    next: rows.results.length === n && last ? `${last.t}_${last.account_id}` : null,
    hidden: false
  };
}
function gridQuery(owner, withHeld, cursor, n) {
  const params = [];
  const arm = (status) => {
    let s = `SELECT rid FROM (SELECT q.rowid AS rid FROM posts q WHERE q.author = ? AND q.status = '${status}'`;
    params.push(owner);
    if (cursor) {
      s += " AND (q.created_at, q.post_id) < (?, ?)";
      params.push(cursor.t, cursor.id);
    }
    s += " ORDER BY q.created_at DESC, q.post_id DESC LIMIT ?)";
    params.push(n);
    return s;
  };
  let ids = arm("visible");
  if (withHeld) ids += " UNION ALL " + arm("held");
  const text = `SELECT p.post_id, p.photo_id, p.flight_number, p.dep, p.arr, p.like_count, p.comment_count, p.status, p.created_at,
    ph.width, ph.height, ph.has_thumb
    FROM posts p LEFT JOIN photos ph ON ph.photo_id = p.photo_id
    WHERE p.rowid IN (${ids}) ORDER BY p.created_at DESC, p.post_id DESC LIMIT ?`;
  params.push(n);
  return { text, params };
}
async function grid(env, s, url, owner, viewer) {
  const { rel } = await loadProfile(env, owner, viewer);
  const before = url.searchParams.get("before");
  const cursor = parsePeopleCursor(before);
  if (before && !cursor) throw new HttpError(400, "bad_cursor");
  const n = pageSize(url.searchParams.get("limit"), GRID_PAGE, MAX_GRID_PAGE);
  if (rel.blocked_by_me) return { posts: [], next: null };
  const q = gridQuery(owner, viewer === owner, cursor, n);
  const rows = await env.DB.prepare(q.text).bind(...q.params).all();
  const posts = await Promise.all(
    rows.results.map(async (r) => ({
      id: r.post_id,
      photo: r.photo_id && r.width && r.height ? {
        url: s.origin + await readPath(s.secret, r.photo_id, "full", s.now),
        thumbURL: r.has_thumb ? s.origin + await readPath(s.secret, r.photo_id, "thumb", s.now) : null,
        width: r.width,
        height: r.height
      } : null,
      flight: r.flight_number && r.dep && r.arr ? { number: r.flight_number, from: r.dep, to: r.arr } : null,
      likes: r.like_count,
      comments: r.comment_count,
      status: r.status,
      createdAt: r.created_at
    }))
  );
  const last = rows.results[rows.results.length - 1];
  return { posts, next: rows.results.length === n && last ? `${last.created_at}_${last.post_id}` : null };
}
async function places(env, owner, viewer) {
  const { rel, details } = await loadProfile(env, owner, viewer);
  if (rel.blocked_by_me) return { airports: [], routes: [], hidden: false };
  if (!details) return { airports: [], routes: [], hidden: true };
  const [a, r] = await env.DB.batch([
    env.DB.prepare("SELECT code, n FROM profile_places WHERE account_id = ?1 AND kind = 'a' ORDER BY n DESC, code LIMIT ?2").bind(owner, MAX_PLACES),
    env.DB.prepare("SELECT code, n FROM profile_places WHERE account_id = ?1 AND kind = 'r' ORDER BY n DESC, code LIMIT ?2").bind(owner, MAX_PLACES)
  ]);
  const list2 = (x) => x.results.map((p) => ({ code: p.code, posts: p.n }));
  return { airports: list2(a), routes: list2(r), hidden: false };
}
var REASONS = ["home", "airport", "route", "popular"];
async function popular(env, url, ctx) {
  const cache = edgeCache2();
  const key = new Request(`${url.origin}/profile-cache/v1/popular`);
  const hit = cache ? await cache.match(key) : void 0;
  if (hit) return await hit.json();
  const rows = await env.DB.prepare(
    `SELECT p.account_id FROM profiles p
     WHERE (p.followers_count > 0 OR p.posts_count > 0) AND p.is_private = 0
       AND EXISTS (SELECT 1 FROM accounts a WHERE a.account_id = p.account_id AND a.status = 'active')
     ORDER BY p.followers_count DESC, p.account_id DESC LIMIT ?1`
  ).bind(SUGGEST_CANDIDATES).all();
  const ids = rows.results.map((r) => r.account_id);
  if (cache) {
    const copy = new Response(JSON.stringify(ids), { headers: { "content-type": "application/json", "cache-control": `public, max-age=${POPULAR_CACHE_SECONDS}` } });
    await later2(ctx, cache.put(key, copy));
  }
  return ids;
}
async function homeCandidates(env, viewer, home, now) {
  const since = (now - ACTIVE_DAYS * 86400) * 1e3;
  const [based, posting] = await env.DB.batch([
    env.DB.prepare(
      `SELECT account_id FROM profiles WHERE home_airport = ?1 AND last_post_at > ?2 AND account_id <> ?3
       ORDER BY last_post_at DESC LIMIT ?4`
    ).bind(home, since, viewer, SUGGEST_HOME),
    env.DB.prepare(
      `SELECT x.account_id FROM (SELECT account_id FROM profile_places WHERE kind = 'a' AND code = ?1 LIMIT ?5) x
       JOIN profiles p ON p.account_id = x.account_id
       WHERE x.account_id <> ?3 AND p.last_post_at > ?2 ORDER BY p.last_post_at DESC LIMIT ?4`
    ).bind(home, since, viewer, SUGGEST_HOME, SUGGEST_AIRPORT_ROWS)
  ]);
  const ids = (r) => r.results.map((x) => x.account_id);
  return [
    ...ids(based).map((id) => ({ id, reason: "home", code: home })),
    ...ids(posting).map((id) => ({ id, reason: "airport", code: home }))
  ];
}
async function routeCandidates(env, viewer) {
  const mine = await env.DB.prepare("SELECT code FROM profile_places WHERE account_id = ?1 AND kind = 'r' ORDER BY n DESC, code LIMIT ?2").bind(viewer, SUGGEST_ROUTES).all();
  if (mine.results.length === 0) return [];
  const rows = await env.DB.prepare(
    `SELECT pp.account_id, MIN(pp.code) AS route FROM json_each(?1) r
     JOIN profile_places pp ON pp.rowid IN (
       SELECT q.rowid FROM profile_places q WHERE q.kind = 'r' AND q.code = r.value AND q.account_id <> ?2 LIMIT ?3)
     GROUP BY pp.account_id`
  ).bind(JSON.stringify(mine.results.map((m) => m.code)), viewer, SUGGEST_PER_ROUTE).all();
  return rows.results.map((r) => ({ id: r.account_id, reason: "route", code: r.route }));
}
function mergeCandidates(lists, viewer, max) {
  const seen = /* @__PURE__ */ new Set([viewer]);
  const out = [];
  for (const list2 of lists) {
    for (const c of list2) {
      if (seen.has(c.id)) continue;
      seen.add(c.id);
      out.push(c);
    }
  }
  return out.slice(0, max);
}
async function suggestions(env, s, url, viewer, ctx) {
  const home = viewer ? (await env.DB.prepare("SELECT home_airport FROM profiles WHERE account_id = ?1").bind(viewer).first())?.home_airport ?? null : null;
  const cache = edgeCache2();
  const key = new Request(`${url.origin}/profile-cache/v1/suggest/${viewer || "anyone"}/${home ?? "none"}`);
  let candidates2 = null;
  const hit = cache ? await cache.match(key) : void 0;
  if (hit) candidates2 = await hit.json();
  if (!candidates2) {
    const byHome = viewer && home ? await homeCandidates(env, viewer, home, s.now) : [];
    const byRoute = viewer ? await routeCandidates(env, viewer) : [];
    const byFollowers = (await popular(env, url, ctx)).map((id) => ({ id, reason: "popular", code: null }));
    candidates2 = mergeCandidates([byHome, byRoute, byFollowers], viewer, SUGGEST_CANDIDATES * 2);
    if (cache) {
      const copy = new Response(JSON.stringify(candidates2), { headers: { "content-type": "application/json", "cache-control": `public, max-age=${SUGGEST_CACHE_SECONDS}` } });
      await later2(ctx, cache.put(key, copy));
    }
  }
  if (candidates2.length === 0) return [];
  const byId = new Map(candidates2.map((c) => [c.id, c]));
  const params = [JSON.stringify(candidates2.map((c) => c.id))];
  let text = `SELECT 0 AS t, ${PERSON_COLUMNS}, 0 AS followed_by_me
    FROM json_each(?1) c JOIN accounts x ON x.account_id = c.value JOIN profiles p ON p.account_id = x.account_id
    LEFT JOIN photos ph ON ph.photo_id = p.avatar_photo_id
    WHERE x.status = 'active' AND p.is_private = 0`;
  if (viewer) {
    text += ` AND x.account_id <> ?2
      AND NOT EXISTS (SELECT 1 FROM follows f WHERE f.follower = ?2 AND f.followee = x.account_id)
      AND NOT EXISTS (SELECT 1 FROM blocks b WHERE b.blocker = ?2 AND b.blocked = x.account_id)
      AND NOT EXISTS (SELECT 1 FROM blocks b WHERE b.blocker = x.account_id AND b.blocked = ?2)`;
    params.push(viewer);
  }
  const rows = await env.DB.prepare(text).bind(...params).all();
  const ranked = rankSuggestions(rows.results, new Map(candidates2.map((c) => [c.id, c.reason]))).slice(0, SUGGESTIONS);
  return Promise.all(
    ranked.map(async (r) => {
      const c = byId.get(r.account_id);
      return { ...await personJSON(s, r, viewer), reason: c?.reason ?? "popular", reasonCode: c?.code ?? null };
    })
  );
}
function rankSuggestions(rows, reasonOf) {
  const rank = (id) => REASONS.indexOf(reasonOf.get(id) ?? "popular");
  return [...rows].sort((a, b) => {
    const ra = rank(a.account_id);
    const rb = rank(b.account_id);
    if (ra !== rb) return ra - rb;
    const fa = a.followers_count ?? 0;
    const fb = b.followers_count ?? 0;
    if (fa !== fb) return fb - fa;
    return a.account_id < b.account_id ? -1 : a.account_id > b.account_id ? 1 : 0;
  });
}

// src/idempotency.ts
var IDEMPOTENCY_TTL = 86400;
var IDEMPOTENCY_STALE = 60;
var KEY = /^[A-Za-z0-9-]{1,64}$/;
function idempotencyKey(req) {
  const raw = req.headers.get("idempotency-key");
  if (raw === null) return null;
  const key = raw.trim();
  if (!KEY.test(key)) throw new HttpError(400, "bad_idempotency_key");
  return key;
}
var TAKEN_OVER = "claim_taken_over";
async function claim(env, accountId, key, route, now) {
  const [taken, row] = await env.DB.batch([
    env.DB.prepare(
      `INSERT INTO idempotency (account_id, idem_key, route, state, created_at) VALUES (?1, ?2, ?3, 'pending', ?4)
       ON CONFLICT (account_id, idem_key) DO UPDATE SET route = excluded.route, state = 'pending', result = NULL, created_at = excluded.created_at
       WHERE idempotency.created_at < ?5 OR (idempotency.state = 'pending' AND idempotency.created_at < ?6)
       RETURNING 1 AS mine`
    ).bind(accountId, key, route, now, now - IDEMPOTENCY_TTL, now - IDEMPOTENCY_STALE),
    env.DB.prepare("SELECT route, state, result FROM idempotency WHERE account_id = ?1 AND idem_key = ?2").bind(accountId, key)
  ]);
  if (taken.results.length) return { kind: "mine" };
  const r = row.results[0];
  if (r && r.route !== route) throw new HttpError(422, "idempotency_key_reused");
  if (r && r.state === "done" && r.result !== null) return { kind: "replay", result: r.result };
  throw new HttpError(409, "request_in_progress");
}
async function once(env, accountId, key, route, now, work, replay) {
  if (!key) return work(null);
  const claimed = await claim(env, accountId, key, route, now);
  if (claimed.kind === "replay") {
    const answer = await replay(JSON.parse(claimed.result));
    if (answer) {
      answer.headers.set("idempotent-replayed", "true");
      return answer;
    }
    await env.DB.prepare("UPDATE idempotency SET state = 'pending', result = NULL, created_at = ?3 WHERE account_id = ?1 AND idem_key = ?2").bind(accountId, key, now).run();
  }
  const claimedAt = now;
  const c = {
    done: (result) => [
      env.DB.prepare("UPDATE idempotency SET state = 'done', result = ?3 WHERE account_id = ?1 AND idem_key = ?2 AND created_at = ?4 AND state = 'pending'").bind(
        accountId,
        key,
        JSON.stringify(result),
        claimedAt
      ),
      // No row changed: the claim is someone else's now. json() of text that isn't JSON fails, and the batch with it.
      env.DB.prepare("SELECT json(CASE WHEN changes() = 1 THEN '1' ELSE ?1 END) AS ok").bind(TAKEN_OVER)
    ]
  };
  try {
    return await work(c);
  } catch (e) {
    const after = await env.DB.batch([
      env.DB.prepare("DELETE FROM idempotency WHERE account_id = ?1 AND idem_key = ?2 AND state = 'pending' AND created_at = ?3").bind(accountId, key, claimedAt),
      env.DB.prepare("SELECT created_at FROM idempotency WHERE account_id = ?1 AND idem_key = ?2").bind(accountId, key)
    ]).catch(() => null);
    const row = after?.[1].results?.[0];
    if (row && row.created_at !== claimedAt && !(e instanceof HttpError)) throw new HttpError(409, "request_in_progress");
    throw e;
  }
}

// src/social.ts
var SMALL_BODY = 16384;
var MAX_CAPTION = 500;
var MAX_COMMENT = 300;
var MAX_NAME = 30;
var PAGE_SIZE = 20;
var MAX_PAGE_SIZE = 50;
var COMMENTS_PAGE = 50;
var MAX_ROUTES = 40;
var MAX_FOLLOWS = 1e3;
var MAX_BLOCKS = 1e3;
var MAX_UNPOSTED_UPLOADS = 10;
var CLEANUP_BATCH = 50;
var CLEANUP_ROWS = 500;
var SOCIAL_LIMITS = {
  /** New accounts per hour from one IP. */
  accountsPerHour: 5,
  postsPerHour: 10,
  postsPerDay: 30,
  postsPerHourPerIp: 60,
  uploadsPerHour: 20,
  uploadsPerHourPerIp: 120,
  commentsPerHour: 60,
  commentsPerHourPerIp: 300,
  /** Likes and unlikes. */
  likesPerHour: 300,
  likesPerHourPerIp: 1500,
  reportsPerDay: 20,
  reportsPerDayPerIp: 100,
  /** Follows, blocks and undoing either. */
  followsPerHour: 60,
  followsPerHourPerIp: 300,
  /** Photo reads per minute from one IP that miss the edge cache (a feed page shows up to 20 photos). */
  photoReadsPerMinute: 600,
  /**
   * D1 rows one account's "Following" pages may read in a day on the per-followee path (see queryPage). About 35 to
   * 80 of the dearest pages (1,000 quiet follows), hundreds for most people; 4% of the free plan's 5 million a day.
   */
  feedRowsPerDay: 2e5
};
function socialLimits(env) {
  return configured(env, SOCIAL_LIMITS);
}
function feedCacheSeconds(env) {
  const raw = env.FEED_CACHE_SECONDS?.trim();
  if (!raw) return 30;
  const n = Number(raw);
  return Number.isInteger(n) && n >= 0 ? Math.min(n, 300) : 30;
}
function edgeCache() {
  return typeof caches === "undefined" ? null : caches.default;
}
async function later(ctx, work) {
  if (ctx) ctx.waitUntil(work.catch(() => void 0));
  else await work.catch(() => void 0);
}
function socialFeatures(env) {
  const on = Boolean(env.FEED_SECRET);
  return { social: on, socialPhotos: on ? storageKind(env) : null, socialJobs: on && Boolean(env.JOBS_TOKEN) };
}
async function accountFor(env, keyId) {
  return env.DB.prepare(
    "SELECT a.account_id, a.display_name, a.status, a.created_at FROM account_keys k JOIN accounts a ON a.account_id = k.account_id WHERE k.key_id = ?1"
  ).bind(keyId).first();
}
async function requireAccount(env, keyId) {
  const a = await accountFor(env, keyId);
  if (!a) throw new HttpError(403, "no_account");
  if (a.status !== "active") throw new HttpError(403, "account_suspended");
  return a;
}
function limitAction(env, now, rules) {
  return enforce(env.DB, now, rules);
}
function accountJSON(a) {
  return { id: a.account_id, displayName: a.display_name, createdAt: a.created_at, signIn: ["device"] };
}
async function handleSocial(req, env, url, keyId, ip, now, ctx) {
  if (!env.FEED_SECRET) throw new HttpError(501, "social_disabled");
  const secret = env.FEED_SECRET;
  const origin = url.origin;
  const path = url.pathname.slice("/v1/social".length);
  const m = req.method;
  let r;
  if (path === "/me/profile" || path.startsWith("/profiles/")) return handleProfiles(req, env, url, path, keyId, ip, now, ctx);
  if (path === "/links" || path.startsWith("/links/")) return handleLinks(req, env, secret, path, keyId, ip, now);
  if (path === "/me") {
    if (m === "GET") {
      const a = await accountFor(env, keyId);
      if (!a) throw new HttpError(404, "no_account");
      return json({ account: accountJSON(a) });
    }
    if (m === "PUT") return putMe(env, keyId, await readJSON(req, SMALL_BODY), ip, now);
    if (m === "DELETE") return deleteMe(env, keyId);
    throw new HttpError(405, "method_not_allowed");
  }
  if (path === "/uploads" && m === "POST") {
    const a = await requireAccount(env, keyId);
    return once(
      env,
      a.account_id,
      idempotencyKey(req),
      "upload",
      now,
      async (claim2) => newUpload(env, secret, origin, a, await readJSON(req, SMALL_BODY), ip, now, claim2),
      (r2) => replayUpload(env, secret, origin, a, r2.photoId, now)
    );
  }
  if ((r = /^\/uploads\/([^/]+)$/.exec(path)) && m === "PUT") {
    precheckUpload(req);
    return putUpload(req, env, secret, url, r[1], await requireAccount(env, keyId), now);
  }
  if ((r = /^\/uploads\/([^/]+)\/thumb$/.exec(path)) && m === "PUT") return putClientThumb(req, env, secret, url, r[1], () => requireAccount(env, keyId), now);
  const ranked = await handleRanking(env, url, path, m, keyId, ctx);
  if (ranked) return ranked;
  if (path === "/posts") {
    if (m === "GET") return listPosts(env, secret, origin, url, await viewerId(env, keyId), now, ctx);
    if (m === "POST") {
      const a = await requireAccount(env, keyId);
      return once(
        env,
        a.account_id,
        idempotencyKey(req),
        "post",
        now,
        async (claim2) => createPost(env, secret, origin, a, await readJSON(req, SMALL_BODY), ip, now, claim2),
        (r2) => replayPost(env, secret, origin, a, r2.postId, now)
      );
    }
    throw new HttpError(405, "method_not_allowed");
  }
  if (r = /^\/posts\/([^/]+)$/.exec(path)) {
    if (m === "GET") return getPost(env, secret, origin, r[1], await viewerId(env, keyId), now);
    if (m === "DELETE") return deletePost(env, r[1], await requireAccount(env, keyId));
    throw new HttpError(405, "method_not_allowed");
  }
  if (r = /^\/posts\/([^/]+)\/like$/.exec(path)) {
    if (m === "PUT" || m === "DELETE") return like(env, r[1], await requireAccount(env, keyId), m === "PUT", ip, now);
    throw new HttpError(405, "method_not_allowed");
  }
  if (r = /^\/posts\/([^/]+)\/comments$/.exec(path)) {
    if (m === "GET") return listComments(env, r[1], url, await viewerId(env, keyId));
    if (m === "POST") {
      const a = await requireAccount(env, keyId);
      const postId = r[1];
      return once(
        env,
        a.account_id,
        idempotencyKey(req),
        `comment:${postId}`,
        now,
        async (claim2) => addComment(env, postId, a, await readJSON(req, SMALL_BODY), ip, now, claim2),
        async (stored) => json({ comment: stored.comment })
      );
    }
    throw new HttpError(405, "method_not_allowed");
  }
  if ((r = /^\/comments\/([^/]+)$/.exec(path)) && m === "DELETE") return deleteComment(env, r[1], await requireAccount(env, keyId));
  if (path === "/reports" && m === "POST") return report(env, await requireAccount(env, keyId), await readJSON(req, SMALL_BODY), ip, now, url.origin);
  if (path === "/follows" && m === "GET") return listRelations(env, "follows", await requireAccount(env, keyId));
  if (path === "/blocks" && m === "GET") return listRelations(env, "blocks", await requireAccount(env, keyId));
  if (r = /^\/(follows|blocks)\/([^/]+)$/.exec(path)) {
    const kind = r[1];
    if (m === "PUT") return relate(env, kind, await requireAccount(env, keyId), r[2], ip, now);
    if (m === "DELETE") return unrelate(env, kind, await requireAccount(env, keyId), r[2], ip, now);
    throw new HttpError(405, "method_not_allowed");
  }
  if (path.startsWith("/activity") || path === "/push") return handleActivity(req, env, url, path, keyId);
  throw new HttpError(404, "not_found");
}
async function viewerId(env, keyId) {
  const a = await accountFor(env, keyId);
  return a && a.status === "active" ? a.account_id : "";
}
async function cleanName(raw) {
  const name = cleanText(raw, MAX_NAME);
  if (!name || name.includes("\n") || [...name].length < 2) throw new HttpError(400, "bad_name");
  const check2 = await checkText(name);
  if (check2.blocked || check2.masked > 0 || check2.hasLink) throw new HttpError(400, "name_not_allowed");
  return name;
}
async function putMe(env, keyId, body, ip, now) {
  const name = await cleanName(body.displayName);
  const existing = await accountFor(env, keyId);
  if (existing) {
    if (existing.status !== "active") throw new HttpError(403, "account_suspended");
    await env.DB.prepare("UPDATE accounts SET display_name = ?2 WHERE account_id = ?1").bind(existing.account_id, name).run();
    return json({ account: accountJSON({ ...existing, display_name: name }) });
  }
  await limitAction(env, now, [[`acct:${ip}`, socialLimits(env).accountsPerHour, 3600]]);
  const a = { account_id: newId(), display_name: name, status: "active", created_at: Date.now() };
  await env.DB.batch([
    env.DB.prepare("INSERT INTO accounts (account_id, display_name, created_at, status) VALUES (?1, ?2, ?3, 'active')").bind(a.account_id, name, a.created_at),
    env.DB.prepare("INSERT INTO account_keys (key_id, account_id, kind, created_at) VALUES (?1, ?2, 'device', ?3)").bind(keyId, a.account_id, a.created_at)
  ]);
  return json({ account: accountJSON(a) });
}
async function deleteAccount(env, accountId) {
  const photos = await env.DB.prepare("SELECT photo_id, storage FROM photos WHERE owner = ?1").bind(accountId).all();
  await deletePhotos(env, photos.results);
  const posts = "SELECT post_id FROM posts WHERE author = ?1";
  await env.DB.batch([
    // Counts on other people's posts first, while the likes and comments are still there.
    env.DB.prepare("UPDATE posts SET like_count = MAX(0, like_count - 1) WHERE post_id IN (SELECT post_id FROM likes WHERE account_id = ?1)").bind(accountId),
    env.DB.prepare(
      `UPDATE posts SET comment_count = MAX(0, comment_count -
         (SELECT COUNT(*) FROM comments c WHERE c.post_id = posts.post_id AND c.author = ?1 AND c.status = 'visible'))
       WHERE post_id IN (SELECT post_id FROM comments WHERE author = ?1 AND status = 'visible')`
    ).bind(accountId),
    env.DB.prepare("DELETE FROM likes WHERE account_id = ?1").bind(accountId),
    env.DB.prepare(`DELETE FROM likes WHERE post_id IN (${posts})`).bind(accountId),
    env.DB.prepare(
      `DELETE FROM reports WHERE kind = 'comment' AND target IN (SELECT comment_id FROM comments WHERE author = ?1 OR post_id IN (${posts}))`
    ).bind(accountId),
    env.DB.prepare("DELETE FROM comments WHERE author = ?1").bind(accountId),
    env.DB.prepare(`DELETE FROM comments WHERE post_id IN (${posts})`).bind(accountId),
    env.DB.prepare("DELETE FROM reports WHERE reporter = ?1").bind(accountId),
    env.DB.prepare(`DELETE FROM reports WHERE kind = 'post' AND target IN (${posts})`).bind(accountId),
    env.DB.prepare(`DELETE FROM jobs WHERE target IN (${posts}) OR target IN (SELECT 'thumb:' || post_id FROM posts WHERE author = ?1)`).bind(accountId),
    env.DB.prepare("DELETE FROM jobs WHERE target IN (?1, ?2)").bind(...profileJobTargets(accountId)),
    env.DB.prepare("DELETE FROM reports WHERE kind = 'account' AND target = ?1").bind(accountId),
    env.DB.prepare("DELETE FROM posts WHERE author = ?1").bind(accountId),
    env.DB.prepare("DELETE FROM follows WHERE follower = ?1 OR followee = ?1").bind(accountId),
    env.DB.prepare("DELETE FROM blocks WHERE blocker = ?1 OR blocked = ?1").bind(accountId),
    env.DB.prepare("DELETE FROM account_keys WHERE account_id = ?1").bind(accountId),
    // Stored replies to repeated requests hold the account's own comments and name (src/idempotency.ts).
    env.DB.prepare("DELETE FROM idempotency WHERE account_id = ?1").bind(accountId),
    env.DB.prepare("DELETE FROM accounts WHERE account_id = ?1").bind(accountId),
    ...accountActivityDeletes(env, accountId),
    ...accountLinkDeletes(env, accountId)
  ]);
}
async function deleteMe(env, keyId) {
  const a = await accountFor(env, keyId);
  if (a) await deleteAccount(env, a.account_id);
  return json({ deleted: Boolean(a) });
}
async function newUpload(env, secret, origin, a, body, ip, now, claim2 = null) {
  const { type, bytes, width, height } = body;
  if (typeof type !== "string" || !PHOTO_TYPES.includes(type)) throw new HttpError(400, "bad_type");
  if (typeof bytes !== "number" || !Number.isInteger(bytes) || bytes < 100 || bytes > MAX_PHOTO_BYTES) throw new HttpError(400, "bad_size");
  for (const d of [width, height]) {
    if (typeof d !== "number" || !Number.isInteger(d) || d < MIN_PHOTO_SIDE || d > MAX_PHOTO_SIDE) throw new HttpError(400, "bad_dimensions");
  }
  if (width * height > MAX_PHOTO_PIXELS) throw new HttpError(400, "bad_dimensions");
  const odd = photoShapeProblem(width, height);
  if (odd) throw new HttpError(400, odd);
  const lim = socialLimits(env);
  await limitAction(env, now, [
    [`upl:${a.account_id}`, lim.uploadsPerHour, 3600],
    [`upl:ip:${ip}`, lim.uploadsPerHourPerIp, 3600]
  ]);
  const pending = await env.DB.prepare("SELECT COUNT(*) AS n FROM photos WHERE owner = ?1 AND status IN ('pending', 'uploaded')").bind(a.account_id).first();
  if ((pending?.n ?? 0) >= MAX_UNPOSTED_UPLOADS) throw new HttpError(429, "too_many_uploads");
  const id = newId();
  const insert2 = env.DB.prepare(
    "INSERT INTO photos (photo_id, owner, status, content_type, bytes, width, height, storage, created_at, tint) VALUES (?1, ?2, 'pending', ?3, ?4, ?5, ?6, ?7, ?8, ?9)"
  ).bind(id, a.account_id, type, bytes, width, height, storageKind(env), now, photoTint(body.tint));
  await env.DB.batch(claim2 ? [insert2, ...claim2.done({ photoId: id })] : [insert2]);
  return uploadTicket(secret, origin, a, id, now);
}
async function uploadTicket(secret, origin, a, id, now) {
  const exp = now + UPLOAD_TTL;
  const sig = await signUpload(secret, id, a.account_id, exp);
  return json({ photoId: id, uploadURL: `${origin}/v1/social/uploads/${id}?exp=${exp}&sig=${sig}`, thumbUploadURL: thumbUploadURL(origin, id, exp, sig), expiresAt: exp * 1e3 });
}
async function replayUpload(env, secret, origin, a, photoId, now) {
  const row = await env.DB.prepare("SELECT owner, status FROM photos WHERE photo_id = ?1").bind(photoId).first();
  if (!row || row.owner !== a.account_id || row.status !== "pending") return null;
  return uploadTicket(secret, origin, a, photoId, now);
}
function uploadType(req) {
  return (req.headers.get("content-type") ?? "").toLowerCase().split(";")[0].trim();
}
function precheckUpload(req) {
  const declared = req.headers.get("content-length");
  if (declared !== null && (!/^\d+$/.test(declared) || Number(declared) > MAX_PHOTO_BYTES)) throw new HttpError(413, "too_large");
  if (!PHOTO_TYPES.includes(uploadType(req))) throw new HttpError(415, "wrong_type");
}
async function putUpload(req, env, secret, url, id, a, now) {
  if (!ID.test(id)) throw new HttpError(404, "not_found");
  const exp = Number(url.searchParams.get("exp") ?? "");
  const sig = url.searchParams.get("sig") ?? "";
  if (!Number.isInteger(exp) || exp < now || !/^[0-9a-f]{64}$/.test(sig)) throw new HttpError(403, "bad_signature");
  if (!sameHex(sig, await signUpload(secret, id, a.account_id, exp))) throw new HttpError(403, "bad_signature");
  const row = await env.DB.prepare("SELECT owner, status, content_type, storage, width, height FROM photos WHERE photo_id = ?1").bind(id).first();
  if (!row || row.owner !== a.account_id) throw new HttpError(404, "not_found");
  if (row.status !== "pending") throw new HttpError(409, "already_uploaded");
  const type = uploadType(req);
  if (type !== row.content_type) throw new HttpError(415, "wrong_type");
  const bytes = await readBody(req, MAX_PHOTO_BYTES);
  if (!looksLike(type, bytes)) throw new HttpError(400, "not_an_image");
  const mismatch = declaredSizeProblem(type, bytes, row);
  if (mismatch) throw new HttpError(400, mismatch);
  await putBytes(env, row.storage, id, "full", type, bytes);
  await env.DB.prepare("UPDATE photos SET status = 'uploaded', bytes = ?2 WHERE photo_id = ?1").bind(id, bytes.byteLength).run();
  await enqueue(env, "thumbnail", id, now);
  return json({ photoId: id, bytes: bytes.byteLength });
}
function photoHeaders(contentType, exp, now) {
  const maxAge = Math.max(0, Math.min(exp - now, 2 * READ_TTL));
  return {
    "content-type": contentType,
    "cache-control": `private, max-age=${maxAge}, immutable`,
    "x-content-type-options": "nosniff",
    "content-security-policy": "default-src 'none'",
    "cross-origin-resource-policy": "same-origin",
    "referrer-policy": "no-referrer"
  };
}
async function handlePhotoRead(req, env, url, ip, now, ctx) {
  if (req.method !== "GET" && req.method !== "HEAD") throw new HttpError(405, "method_not_allowed");
  if (!env.FEED_SECRET) throw new HttpError(404, "not_found");
  const m = /^\/ph\/([^/]+)\/(full|thumb)$/.exec(url.pathname);
  if (!m || !ID.test(m[1])) throw new HttpError(404, "not_found");
  const [, id, variant] = m;
  const exp = Number(url.searchParams.get("exp") ?? "");
  const sig = url.searchParams.get("sig") ?? "";
  if (!Number.isInteger(exp) || exp < now || !/^[0-9a-f]{64}$/.test(sig)) throw new HttpError(403, "bad_signature");
  if (!sameHex(sig, await signRead(env.FEED_SECRET, id, variant, exp))) throw new HttpError(403, "bad_signature");
  const etag = photoETag(id, variant);
  if (etagMatches(req, etag)) return new Response(null, { status: 304, headers: { etag, "cache-control": photoHeaders("", exp, now)["cache-control"] } });
  const cache = edgeCache();
  const key = new Request(`${url.origin}/ph-cache/${id}/${variant}`);
  const cached = cache ? await cache.match(key) : void 0;
  if (cached) {
    const type2 = cached.headers.get("content-type") ?? "image/jpeg";
    if (req.method === "HEAD") await cached.body?.cancel();
    return new Response(req.method === "HEAD" ? null : cached.body, { headers: { ...photoHeaders(type2, exp, now), etag, "x-photo-cache": "hit" } });
  }
  await minuteLimit(env.DB, env.PHOTO_LIMITER, `ph:${ip}`, socialLimits(env).photoReadsPerMinute, now);
  const row = await env.DB.prepare("SELECT status, content_type, storage, has_thumb FROM photos WHERE photo_id = ?1").bind(id).first();
  if (!row || row.status === "pending" || row.status === "held" || variant === "thumb" && !row.has_thumb) throw new HttpError(404, "not_found");
  const bytes = await getBytes(env, row.storage, id, variant);
  if (!bytes) throw new HttpError(404, "not_found");
  const type = variant === "thumb" ? "image/jpeg" : row.content_type;
  if (cache) {
    const copy = new Response(bytes, { headers: { "content-type": type, "cache-control": `public, max-age=${PHOTO_EDGE_SECONDS}` } });
    await later(ctx, cache.put(key, copy));
  }
  return new Response(req.method === "HEAD" ? null : bytes, { headers: { ...photoHeaders(type, exp, now), etag, "x-photo-cache": "miss" } });
}
function parseFlight(raw) {
  if (raw == null) return null;
  if (typeof raw !== "object" || Array.isArray(raw)) throw new HttpError(400, "bad_flight");
  const f = raw;
  const number = typeof f.number === "string" ? f.number.trim().toUpperCase().replace(/\s+/g, " ") : "";
  const from = typeof f.from === "string" ? f.from.trim().toUpperCase() : "";
  const to = typeof f.to === "string" ? f.to.trim().toUpperCase() : "";
  const date = typeof f.date === "string" ? f.date : "";
  if (!/^[A-Z0-9]{2,3} ?\d{1,4}[A-Z]?$/.test(number)) throw new HttpError(400, "bad_flight");
  if (!/^[A-Z]{3}$/.test(from) || !/^[A-Z]{3}$/.test(to) || from === to) throw new HttpError(400, "bad_flight");
  if (!/^\d{4}-\d{2}-\d{2}$/.test(date) || Number.isNaN(Date.parse(date + "T00:00:00Z"))) throw new HttpError(400, "bad_flight");
  const opt = (v, max) => {
    if (v == null || v === "") return null;
    const t = cleanText(v, max);
    if (t === null || t.includes("\n")) throw new HttpError(400, "bad_flight");
    return t;
  };
  const registration = opt(f.registration, 10);
  if (registration && !/^[A-Za-z0-9-]{2,10}$/.test(registration)) throw new HttpError(400, "bad_flight");
  return { number, airline: opt(f.airline, 60), from, to, date, aircraft: opt(f.aircraft, 60), registration: registration?.toUpperCase() ?? null };
}
async function postJSON(row, viewer, secret, origin, now) {
  return {
    id: row.post_id,
    author: { id: row.author, displayName: row.author_name, avatar: await authorAvatar(row, secret, origin, now) },
    caption: row.caption,
    flight: row.flight_number ? { number: row.flight_number, airline: row.airline, from: row.dep, to: row.arr, date: row.flight_date, aircraft: row.aircraft, registration: row.registration } : null,
    photo: row.photo_id && row.width && row.height ? {
      url: origin + await readPath(secret, row.photo_id, "full", now),
      // No thumbnail until the background helper makes one (or ever, without it): the app shows the full photo.
      thumbURL: row.has_thumb ? origin + await readPath(secret, row.photo_id, "thumb", now) : null,
      width: row.width,
      height: row.height,
      tint: row.tint ?? null
    } : null,
    likes: row.like_count,
    comments: row.comment_count,
    likedByMe: row.liked === 1,
    mine: viewer !== "" && row.author === viewer,
    // Only ever "held" on your own posts: everyone else sees visible posts only.
    status: row.status,
    createdAt: row.created_at
  };
}
async function authorAvatar(row, secret, origin, now) {
  if (!row.author_avatar) return null;
  return {
    url: origin + await readPath(secret, row.author_avatar, "full", now),
    thumbURL: row.author_avatar_thumb ? origin + await readPath(secret, row.author_avatar, "thumb", now) : null
  };
}
var POST_COLUMNS = `p.post_id, p.author, a.display_name AS author_name, p.caption, p.photo_id, p.flight_number, p.airline, p.dep, p.arr,
  p.flight_date, p.aircraft, p.registration, p.status, p.like_count, p.comment_count, p.created_at,
  ph.width, ph.height, ph.has_thumb, ph.tint, pf.avatar_photo_id AS author_avatar, av.has_thumb AS author_avatar_thumb`;
var POST_FROM = `FROM posts p JOIN accounts a ON a.account_id = p.author LEFT JOIN photos ph ON ph.photo_id = p.photo_id
  LEFT JOIN profiles pf ON pf.account_id = p.author LEFT JOIN photos av ON av.photo_id = pf.avatar_photo_id`;
function postSelect(withViewer) {
  const liked = withViewer ? "EXISTS (SELECT 1 FROM likes l WHERE l.post_id = p.post_id AND l.account_id = ?)" : "0";
  return `SELECT ${POST_COLUMNS}, ${liked} AS liked ${POST_FROM}`;
}
var POST_SELECT = postSelect(true);
var POST_VISIBLE = `a.status = 'active'
  AND (p.status = 'visible' OR (p.author = ? AND p.status <> 'removed'))
  AND p.author NOT IN (SELECT blocked FROM blocks WHERE blocker = ?)
  AND p.author NOT IN (SELECT blocker FROM blocks WHERE blocked = ?)`;
function parseCursor(raw) {
  if (!raw) return null;
  const m = /^(\d{1,15})_([A-Za-z0-9_-]{22})$/.exec(raw);
  return m ? { t: Number(m[1]), id: m[2] } : null;
}
function cursorOf(createdAt, id) {
  return `${createdAt}_${id}`;
}
var Sql = class {
  text = "";
  params = [];
  add(text, ...params) {
    this.text += text;
    this.params.push(...params);
    return this;
  }
  append(other) {
    return this.add(other.text, ...other.params);
  }
};
var FOLLOWING_WINDOW = 500;
var FOLLOWING_WALK_MIN = 20;
var NEWEST_FIRST = "ORDER BY q.created_at DESC, q.post_id DESC";
function notBlocked(viewer, author) {
  return new Sql().add(
    ` AND ((NOT EXISTS (SELECT 1 FROM blocks WHERE blocker = ?) AND NOT EXISTS (SELECT 1 FROM blocks WHERE blocked = ?)) OR (${author} NOT IN (SELECT blocked FROM blocks WHERE blocker = ?) AND ${author} NOT IN (SELECT blocker FROM blocks WHERE blocked = ?)))`,
    viewer,
    viewer,
    viewer,
    viewer
  );
}
function postConditions(viewer, f, opts = {}) {
  const s = new Sql();
  s.add(" AND (SELECT x.status FROM accounts x WHERE x.account_id = q.author) = 'active'");
  if (viewer && opts.blocks !== false) s.append(notBlocked(viewer, "q.author"));
  if (f.author) s.add(" AND q.author = ?", f.author);
  if (f.scope === "following" && opts.skip !== "following") s.add(" AND q.author IN (SELECT followee FROM follows WHERE follower = ?)", viewer);
  if (f.routes && opts.skip !== "routes") s.add(" AND (q.dep || '-' || q.arr) IN (SELECT value FROM json_each(?))", JSON.stringify(f.routes));
  if (f.cursor) s.add(" AND (q.created_at, q.post_id) < (?, ?)", f.cursor.t, f.cursor.id);
  return s;
}
function visibleIds(viewer, f) {
  const s = new Sql();
  if (f.routes && !f.author && f.scope !== "mine") {
    const conditions = postConditions(viewer, f, { skip: "routes" });
    const step = postConditions(viewer, { ...f, cursor: null }, { skip: "routes" });
    s.add("WITH RECURSIVE m(rid, t, pid, dep, arr) AS (SELECT p.rowid, p.created_at, p.post_id, p.dep, p.arr FROM json_each(?) r", JSON.stringify(f.routes));
    s.add(" JOIN posts p ON p.rowid = (SELECT q.rowid FROM posts q WHERE q.dep = substr(r.value, 1, 3) AND q.arr = substr(r.value, 5, 3) AND +q.status = 'visible'");
    s.append(conditions).add(` ${NEWEST_FIRST} LIMIT 1)`);
    s.add(" UNION ALL SELECT p.rowid, p.created_at, p.post_id, p.dep, p.arr FROM m JOIN posts p ON p.rowid = (SELECT q.rowid FROM posts q");
    s.add(" WHERE q.dep = m.dep AND q.arr = m.arr AND +q.status = 'visible' AND (q.created_at, q.post_id) < (m.t, m.pid)");
    s.append(step).add(` ${NEWEST_FIRST} LIMIT 1)`);
    return s.add(" ORDER BY 2 DESC, 3 DESC LIMIT ?) SELECT rid FROM m", f.n);
  }
  if (f.scope === "following" && !f.author && f.window) {
    s.add("SELECT rid FROM (SELECT q.rid FROM (SELECT q0.rowid AS rid, q0.author, q0.created_at, q0.post_id FROM posts q0 WHERE q0.status = 'visible'");
    if (f.cursor) s.add(" AND (q0.created_at, q0.post_id) < (?, ?)", f.cursor.t, f.cursor.id);
    s.add(" ORDER BY q0.created_at DESC, q0.post_id DESC LIMIT ?) q WHERE q.author IN (SELECT followee FROM follows WHERE follower = ?)", f.window, viewer);
    s.append(postConditions(viewer, { ...f, cursor: null }, { skip: "following" }));
    return s.add(` ${NEWEST_FIRST} LIMIT ?)`, f.n);
  }
  if (f.scope === "following" && !f.author) {
    const cursor = f.cursor ? new Sql().add(" AND (q.created_at, q.post_id) < (?, ?)", f.cursor.t, f.cursor.id) : new Sql();
    s.add("WITH RECURSIVE m(rid, t, pid, author) AS (SELECT p.rowid, p.created_at, p.post_id, p.author FROM follows fo");
    s.add(" CROSS JOIN posts p ON p.rowid = (SELECT q.rowid FROM posts q WHERE q.author = fo.followee AND q.status = 'visible'").append(cursor);
    s.add(` ${NEWEST_FIRST} LIMIT 1)`);
    s.add(" CROSS JOIN accounts fa ON fa.account_id = fo.followee AND fa.status = 'active' WHERE fo.follower = ?", viewer);
    s.append(notBlocked(viewer, "p.author"));
    s.add(" UNION ALL SELECT p.rowid, p.created_at, p.post_id, p.author FROM m JOIN posts p ON p.rowid = (SELECT q.rowid FROM posts q");
    s.add(` WHERE q.author = m.author AND q.status = 'visible' AND (q.created_at, q.post_id) < (m.t, m.pid) ${NEWEST_FIRST} LIMIT 1)`);
    return s.add(" ORDER BY 2 DESC, 3 DESC LIMIT ?) SELECT rid FROM m", f.n);
  }
  s.add("SELECT rid FROM (SELECT q.rowid AS rid FROM posts q WHERE q.status = 'visible'");
  if (f.scope === "mine") s.add(" AND q.author = ?", viewer);
  s.append(postConditions(viewer, f, { blocks: !(f.scope === "mine" || f.author && f.author === viewer) }));
  return s.add(` ${NEWEST_FIRST} LIMIT ?)`, f.n);
}
function ownHeldIds(viewer, f) {
  if (!viewer || f.scope === "following" || f.author && f.author !== viewer) return null;
  const s = new Sql().add("SELECT rid FROM (SELECT q.rowid AS rid FROM posts q WHERE q.author = ? AND q.status = 'held'", viewer);
  s.append(postConditions(viewer, f, { blocks: false }));
  return s.add(` ${NEWEST_FIRST} LIMIT ?)`, f.n);
}
function feedQuery(viewer, f) {
  const q = new Sql().add(postSelect(Boolean(viewer)), ...viewer ? [viewer] : []);
  q.add(" WHERE p.rowid IN (").append(visibleIds(viewer, f));
  const own = ownHeldIds(viewer, f);
  if (own) q.add(" UNION ALL ").append(own);
  q.add(") ORDER BY p.created_at DESC, p.post_id DESC LIMIT ?", f.n);
  return numbered(q);
}
function numbered(q) {
  const values = [];
  let i = 0;
  const text = q.text.replace(/\?(?!\d)/g, () => {
    const v = q.params[i++];
    let k = values.indexOf(v);
    if (k < 0) k = values.push(v) - 1;
    return `?${k + 1}`;
  });
  if (i !== q.params.length) throw new Error("parameter count mismatch");
  return { text, params: values };
}
async function queryPage(env, secret, origin, viewer, f, now) {
  if ((f.scope === "mine" || f.scope === "following") && !viewer) return { posts: [], next: null };
  let spent = 0;
  const read = async (g) => {
    const q = feedQuery(viewer, g);
    const r = await env.DB.prepare(q.text).bind(...q.params).all();
    spent += r.meta?.rows_read ?? 0;
    return r.results;
  };
  let rows;
  if (f.scope === "following" && !f.author && !f.routes && f.window === void 0) {
    const few = await env.DB.prepare("SELECT count(*) AS n FROM (SELECT 1 FROM follows WHERE follower = ?1 LIMIT ?2)").bind(viewer, FOLLOWING_WALK_MIN).first();
    const many = (few?.n ?? 0) >= FOLLOWING_WALK_MIN;
    rows = many ? await read({ ...f, window: FOLLOWING_WINDOW }) : [];
    if (rows.length < f.n) {
      const bucket = `feedrows:${viewer}`;
      if (many && await current(env.DB, bucket, 86400, now) >= socialLimits(env).feedRowsPerDay) {
        throw new HttpError(429, "feed_budget", retryAfter(now, 86400));
      }
      rows = await read({ ...f, window: 0 });
      if (many) await add(env.DB, bucket, spent, 86400, now);
    }
  } else {
    rows = await read(f);
  }
  const posts = await Promise.all(rows.map((r) => postJSON(r, viewer, secret, origin, now)));
  const last = rows[rows.length - 1];
  return { posts, next: rows.length === f.n && last ? cursorOf(last.created_at, last.post_id) : null };
}
async function listPosts(env, secret, origin, url, viewer, now, ctx) {
  const q = url.searchParams;
  const n = Math.min(MAX_PAGE_SIZE, Math.max(1, Math.floor(Number(q.get("limit") ?? PAGE_SIZE)) || PAGE_SIZE));
  const scope = q.get("scope") ?? "all";
  if (scope !== "all" && scope !== "following" && scope !== "mine") throw new HttpError(400, "bad_scope");
  const author = q.get("author") || null;
  if (author && !ID.test(author)) throw new HttpError(400, "bad_author");
  let routes = null;
  const rawRoutes = q.get("routes");
  if (rawRoutes) {
    const list2 = [...new Set(rawRoutes.toUpperCase().split(","))];
    if (list2.length > MAX_ROUTES || !list2.every((r) => /^[A-Z]{3}-[A-Z]{3}$/.test(r))) throw new HttpError(400, "bad_routes");
    routes = [...new Set(list2.flatMap((r) => [r, r.slice(4) + "-" + r.slice(0, 3)]))];
  }
  const before = q.get("before");
  const cursor = before ? parseCursor(before) : null;
  if (before && !cursor) throw new HttpError(400, "bad_cursor");
  const f = { scope, author, routes, cursor, n };
  const ttl = feedCacheSeconds(env);
  if (scope === "all" && !author && !routes && !cursor && ttl > 0) return everyoneFirstPage(env, secret, origin, url, viewer, n, ttl, now, ctx);
  return json(await queryPage(env, secret, origin, viewer, f, now));
}
async function everyoneFirstPage(env, secret, origin, url, viewer, n, ttl, now, ctx) {
  const cache = edgeCache();
  const key = new Request(`${url.origin}/feed-cache/v1/everyone?limit=${n}`);
  let page = null;
  let state = "miss";
  const hit = cache ? await cache.match(key) : void 0;
  if (hit) {
    page = await hit.json();
    state = "hit";
  }
  if (!page) {
    page = await queryPage(env, secret, origin, "", { scope: "all", author: null, routes: null, cursor: null, n }, now);
    if (cache) {
      const copy = new Response(JSON.stringify(page), { headers: { "content-type": "application/json", "cache-control": `public, max-age=${ttl}` } });
      await later(ctx, cache.put(key, copy));
    }
  }
  const out = viewer ? await personalise(env, secret, origin, page, viewer, n, now) : page;
  return json(out, 200, { "x-feed-cache": state });
}
async function personalise(env, secret, origin, page, viewer, n, now) {
  const full = page.next !== null;
  const last = page.posts[page.posts.length - 1];
  const own = new Sql().add(POST_SELECT, viewer).add(" WHERE p.author = ? AND p.status IN ('visible', 'held')", viewer);
  if (full && last) own.add(" AND (p.created_at, p.post_id) >= (?, ?)", last.createdAt, last.id);
  own.add(" ORDER BY p.created_at DESC, p.post_id DESC LIMIT ?", n);
  const [liked, blocked, mine] = await env.DB.batch([
    env.DB.prepare("SELECT post_id FROM likes WHERE account_id = ?1 AND post_id IN (SELECT value FROM json_each(?2))").bind(viewer, JSON.stringify(page.posts.map((p) => p.id))),
    env.DB.prepare("SELECT blocked AS id FROM blocks WHERE blocker = ?1 UNION SELECT blocker FROM blocks WHERE blocked = ?1").bind(viewer),
    env.DB.prepare(own.text).bind(...own.params)
  ]);
  const likedIds = new Set(liked.results.map((r) => r.post_id));
  const blockedIds = new Set(blocked.results.map((r) => r.id));
  const merged = /* @__PURE__ */ new Map();
  for (const p of page.posts) {
    if (blockedIds.has(p.author.id) || p.author.id === viewer) continue;
    const likedByMe = likedIds.has(p.id);
    merged.set(p.id, { ...p, likedByMe, likes: likedByMe ? Math.max(1, p.likes) : p.likes, mine: false });
  }
  for (const r of mine.results) merged.set(r.post_id, await postJSON(r, viewer, secret, origin, now));
  const all = [...merged.values()].sort((a, b) => b.createdAt - a.createdAt || (a.id < b.id ? 1 : a.id > b.id ? -1 : 0));
  const posts = all.slice(0, n);
  const end = posts[posts.length - 1];
  const next = (full || all.length > n) && end ? cursorOf(end.createdAt, end.id) : null;
  return { posts, next };
}
async function visiblePost(env, postId, viewer) {
  if (!ID.test(postId)) return null;
  return env.DB.prepare(`${POST_SELECT} WHERE p.post_id = ? AND ${POST_VISIBLE}`).bind(viewer, postId, viewer, viewer, viewer).first();
}
async function getPost(env, secret, origin, postId, viewer, now) {
  const row = await visiblePost(env, postId, viewer);
  if (!row) throw new HttpError(404, "post_not_found");
  return json({ post: await postJSON(row, viewer, secret, origin, now) });
}
async function postText(raw, max, allowEmpty) {
  const t = cleanText(raw, max, allowEmpty);
  if (t === null) throw new HttpError(400, "bad_text");
  const check2 = await checkText(t);
  if (check2.blocked) throw new HttpError(400, "text_not_allowed");
  if (check2.hasLink) throw new HttpError(400, "links_not_allowed");
  return check2.text;
}
async function createPost(env, secret, origin, a, body, ip, now, claim2 = null) {
  const caption = await postText(body.caption ?? "", MAX_CAPTION, true);
  const flight = parseFlight(body.flight);
  const photoId = body.photoId == null ? null : body.photoId;
  if (photoId !== null && (typeof photoId !== "string" || !ID.test(photoId))) throw new HttpError(400, "bad_photo");
  if (!photoId && !caption) throw new HttpError(400, "empty_post");
  if (photoId) {
    const p = await env.DB.prepare("SELECT owner, status FROM photos WHERE photo_id = ?1").bind(photoId).first();
    if (!p || p.owner !== a.account_id || p.status !== "uploaded") throw new HttpError(400, "bad_photo");
  }
  const lim = socialLimits(env);
  await limitAction(env, now, [
    [`post:h:${a.account_id}`, lim.postsPerHour, 3600],
    [`post:d:${a.account_id}`, lim.postsPerDay, 86400],
    [`post:ip:${ip}`, lim.postsPerHourPerIp, 3600]
  ]);
  const id = newId();
  const stmts = [
    env.DB.prepare(
      `INSERT INTO posts (post_id, author, caption, photo_id, flight_number, airline, dep, arr, flight_date, aircraft, registration, status, created_at)
       VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, 'visible', ?12)`
    ).bind(
      id,
      a.account_id,
      caption,
      photoId,
      flight?.number ?? null,
      flight?.airline ?? null,
      flight?.from ?? null,
      flight?.to ?? null,
      flight?.date ?? null,
      flight?.aircraft ?? null,
      flight?.registration ?? null,
      Date.now()
    )
  ];
  if (photoId) stmts.push(env.DB.prepare("UPDATE photos SET status = 'attached' WHERE photo_id = ?1 RETURNING has_thumb").bind(photoId));
  stmts.push(...await captionActivity(env, a.account_id, id, caption, ip, now));
  if (claim2) stmts.push(...claim2.done({ postId: id }));
  const results = await env.DB.batch(stmts);
  const attached = photoId ? results[1].results[0] : void 0;
  await enqueuePostChecks(env, id, Boolean(attached?.has_thumb), now);
  const row = await visiblePost(env, id, a.account_id);
  return json({ post: await postJSON(row, a.account_id, secret, origin, now) });
}
async function replayPost(env, secret, origin, a, postId, now) {
  const row = await visiblePost(env, postId, a.account_id);
  if (!row) throw new HttpError(404, "post_not_found");
  return json({ post: await postJSON(row, a.account_id, secret, origin, now) });
}
async function removePostCompletely(env, postId) {
  const p = await env.DB.prepare("SELECT photo_id FROM posts WHERE post_id = ?1").bind(postId).first();
  if (p?.photo_id) await deletePhoto(env, p.photo_id);
  await env.DB.batch(removePostsStatements(env, JSON.stringify([postId])));
}
function removePostsStatements(env, ids) {
  const list2 = "SELECT value FROM json_each(?1)";
  return [
    env.DB.prepare(`DELETE FROM likes WHERE post_id IN (${list2})`).bind(ids),
    env.DB.prepare(`DELETE FROM reports WHERE kind = 'comment' AND target IN (SELECT comment_id FROM comments WHERE post_id IN (${list2}))`).bind(ids),
    env.DB.prepare(`DELETE FROM comments WHERE post_id IN (${list2})`).bind(ids),
    env.DB.prepare(`DELETE FROM reports WHERE kind = 'post' AND target IN (${list2})`).bind(ids),
    env.DB.prepare(`DELETE FROM jobs WHERE target IN (${list2}) OR target IN (SELECT 'thumb:' || value FROM json_each(?1))`).bind(ids),
    env.DB.prepare(`DELETE FROM posts WHERE post_id IN (${list2})`).bind(ids)
  ];
}
async function deletePost(env, postId, a) {
  if (!ID.test(postId)) throw new HttpError(404, "post_not_found");
  const p = await env.DB.prepare("SELECT author FROM posts WHERE post_id = ?1").bind(postId).first();
  if (!p) return json({ deleted: false });
  if (p.author !== a.account_id) throw new HttpError(403, "not_yours");
  await removePostCompletely(env, postId);
  return json({ deleted: true });
}
async function like(env, postId, a, on, ip, now) {
  const row = await visiblePost(env, postId, a.account_id);
  if (!row) throw new HttpError(404, "post_not_found");
  const lim = socialLimits(env);
  await limitAction(env, now, [
    [`like:${a.account_id}`, lim.likesPerHour, 3600],
    [`like:ip:${ip}`, lim.likesPerHourPerIp, 3600]
  ]);
  const [, , counted] = await env.DB.batch([
    on ? env.DB.prepare("INSERT INTO likes (post_id, account_id, created_at) VALUES (?1, ?2, ?3) ON CONFLICT DO NOTHING").bind(postId, a.account_id, Date.now()) : env.DB.prepare("DELETE FROM likes WHERE post_id = ?1 AND account_id = ?2").bind(postId, a.account_id),
    env.DB.prepare(
      on ? "UPDATE posts SET like_count = like_count + 1 WHERE post_id = ?1 AND changes() = 1" : "UPDATE posts SET like_count = MAX(0, like_count - 1) WHERE post_id = ?1 AND changes() = 1"
    ).bind(postId),
    env.DB.prepare("SELECT like_count FROM posts WHERE post_id = ?1").bind(postId),
    ...likeActivity(env, row.author, a.account_id, postId, on)
  ]);
  const likes = counted.results[0]?.like_count ?? 0;
  return json({ liked: on, likes });
}
function commentJSON(c, viewer, postAuthor) {
  return {
    id: c.comment_id,
    author: { id: c.author, displayName: c.author_name },
    text: c.body,
    status: c.status,
    createdAt: c.created_at,
    mine: viewer !== "" && c.author === viewer,
    // The post's author may delete comments on their post.
    canDelete: viewer !== "" && (c.author === viewer || postAuthor === viewer)
  };
}
async function listComments(env, postId, url, viewer) {
  const post = await visiblePost(env, postId, viewer);
  if (!post) throw new HttpError(404, "post_not_found");
  const after = parseCursor(url.searchParams.get("after"));
  const n = COMMENTS_PAGE;
  const q = new Sql().add(
    `SELECT c.comment_id, c.post_id, c.author, a.display_name AS author_name, c.body, c.status, c.created_at
     FROM comments c JOIN accounts a ON a.account_id = c.author
     WHERE c.post_id = ? AND a.status = 'active'`,
    postId
  );
  if (viewer) {
    q.add(" AND (c.status = 'visible' OR (c.author = ? AND c.status <> 'removed'))", viewer);
    q.add(" AND c.author NOT IN (SELECT blocked FROM blocks WHERE blocker = ?) AND c.author NOT IN (SELECT blocker FROM blocks WHERE blocked = ?)", viewer, viewer);
  } else {
    q.add(" AND c.status = 'visible'");
  }
  if (after) q.add(" AND (c.created_at, c.comment_id) > (?, ?)", after.t, after.id);
  q.add(" ORDER BY c.created_at ASC, c.comment_id ASC LIMIT ?", n);
  const rows = await env.DB.prepare(q.text).bind(...q.params).all();
  const last = rows.results[rows.results.length - 1];
  return json({
    comments: rows.results.map((c) => commentJSON(c, viewer, post.author)),
    next: rows.results.length === n && last ? cursorOf(last.created_at, last.comment_id) : null
  });
}
async function addComment(env, postId, a, body, ip, now, claim2 = null) {
  const post = await visiblePost(env, postId, a.account_id);
  if (!post || post.status !== "visible") throw new HttpError(404, "post_not_found");
  const text = await postText(body.text, MAX_COMMENT, false);
  const lim = socialLimits(env);
  await limitAction(env, now, [
    [`cmt:${a.account_id}`, lim.commentsPerHour, 3600],
    [`cmt:ip:${ip}`, lim.commentsPerHourPerIp, 3600]
  ]);
  const c = { comment_id: newId(), post_id: postId, author: a.account_id, author_name: a.display_name, body: text, status: "visible", created_at: Date.now() };
  const out = commentJSON(c, a.account_id, post.author);
  await env.DB.batch([
    env.DB.prepare("INSERT INTO comments (comment_id, post_id, author, body, status, created_at) VALUES (?1, ?2, ?3, ?4, 'visible', ?5)").bind(
      c.comment_id,
      postId,
      a.account_id,
      text,
      c.created_at
    ),
    env.DB.prepare("UPDATE posts SET comment_count = comment_count + 1 WHERE post_id = ?1").bind(postId),
    ...await commentActivity(env, post.author, a.account_id, postId, c.comment_id, text, ip, now),
    ...claim2 ? claim2.done({ comment: out }) : []
  ]);
  return json({ comment: out });
}
function recountComments(env, postId) {
  return env.DB.prepare("UPDATE posts SET comment_count = (SELECT COUNT(*) FROM comments WHERE post_id = ?1 AND status = 'visible') WHERE post_id = ?1").bind(postId);
}
async function deleteComment(env, commentId, a) {
  if (!ID.test(commentId)) throw new HttpError(404, "comment_not_found");
  const c = await env.DB.prepare("SELECT c.author, c.post_id, p.author AS post_author FROM comments c JOIN posts p ON p.post_id = c.post_id WHERE c.comment_id = ?1").bind(commentId).first();
  if (!c) return json({ deleted: false });
  if (c.author !== a.account_id && c.post_author !== a.account_id) throw new HttpError(403, "not_yours");
  await env.DB.batch([
    env.DB.prepare("DELETE FROM reports WHERE kind = 'comment' AND target = ?1").bind(commentId),
    // A visible comment takes one off the count, in the same batch; a held one was never counted.
    env.DB.prepare("DELETE FROM comments WHERE comment_id = ?1 AND status = 'visible'").bind(commentId),
    env.DB.prepare("UPDATE posts SET comment_count = MAX(0, comment_count - 1) WHERE post_id = ?1 AND changes() = 1").bind(c.post_id),
    env.DB.prepare("DELETE FROM comments WHERE comment_id = ?1").bind(commentId)
  ]);
  return json({ deleted: true });
}
var REPORT_REASONS = ["spam", "offensive", "unsafe", "other"];
async function report(env, a, body, ip, now, origin) {
  const { kind, id, reason } = body;
  if (kind !== "post" && kind !== "comment" && kind !== "account") throw new HttpError(400, "bad_kind");
  if (typeof id !== "string" || !ID.test(id)) throw new HttpError(400, "bad_id");
  if (typeof reason !== "string" || !REPORT_REASONS.includes(reason)) throw new HttpError(400, "bad_reason");
  const note = body.note == null || body.note === "" ? null : cleanText(body.note, 200);
  if (note === null && body.note != null && body.note !== "") throw new HttpError(400, "bad_note");
  const target = kind === "post" ? await env.DB.prepare("SELECT author, status, post_id FROM posts WHERE post_id = ?1").bind(id).first() : kind === "comment" ? await env.DB.prepare("SELECT author, status, post_id FROM comments WHERE comment_id = ?1").bind(id).first() : await env.DB.prepare(
    `SELECT a.account_id AS author, CASE WHEN a.status <> 'active' THEN 'removed' WHEN ph.status = 'held' THEN 'held' ELSE 'visible' END AS status, '' AS post_id
             FROM accounts a LEFT JOIN profiles p ON p.account_id = a.account_id LEFT JOIN photos ph ON ph.photo_id = p.avatar_photo_id
             WHERE a.account_id = ?1`
  ).bind(id).first();
  if (!target || target.status === "removed") throw new HttpError(404, "not_found");
  if (target.author === a.account_id) throw new HttpError(400, "own_content");
  const lim = socialLimits(env);
  await limitAction(env, now, [
    [`rep:${a.account_id}`, lim.reportsPerDay, 86400],
    [`rep:ip:${ip}`, lim.reportsPerDayPerIp, 86400]
  ]);
  const threshold = reportThreshold(env.REPORT_HIDE_THRESHOLD);
  const [, counted] = await env.DB.batch([
    env.DB.prepare("INSERT INTO reports (kind, target, reporter, reason, note, created_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6) ON CONFLICT DO NOTHING").bind(
      kind,
      id,
      a.account_id,
      reason,
      note,
      Date.now()
    ),
    env.DB.prepare("SELECT COUNT(*) AS n FROM (SELECT 1 FROM reports WHERE kind = ?1 AND target = ?2 AND resolved = 0 LIMIT ?3)").bind(kind, id, threshold)
  ]);
  const open = counted.results[0]?.n ?? 0;
  let hidden = target.status === "held";
  if (!hidden && open >= threshold) {
    hidden = true;
    if (kind === "post") {
      await env.DB.prepare("UPDATE posts SET status = 'held', held_reason = 'reports' WHERE post_id = ?1 AND status = 'visible'").bind(id).run();
    } else if (kind === "account") {
      const held = await holdAvatarStatement(env, id).all();
      hidden = held.results.length > 0;
      for (const h of held.results) await forgetCachedPhoto(origin, h.photo_id);
    } else {
      await env.DB.batch([
        env.DB.prepare("UPDATE comments SET status = 'held' WHERE comment_id = ?1 AND status = 'visible'").bind(id),
        env.DB.prepare("UPDATE posts SET comment_count = MAX(0, comment_count - 1) WHERE post_id = ?1 AND changes() = 1").bind(target.post_id)
      ]);
    }
  }
  return json({ reported: true, hidden });
}
async function relate(env, kind, a, other, ip, now) {
  if (!ID.test(other) || other === a.account_id) throw new HttpError(400, "bad_account");
  const exists = await env.DB.prepare("SELECT status FROM accounts WHERE account_id = ?1").bind(other).first();
  if (!exists) throw new HttpError(404, "account_not_found");
  await relationLimit(env, a, ip, now);
  if (kind === "follows") {
    const [blocked, count3] = await env.DB.batch([
      env.DB.prepare("SELECT 1 AS x FROM blocks WHERE (blocker = ?1 AND blocked = ?2) OR (blocker = ?2 AND blocked = ?1) LIMIT 1").bind(a.account_id, other),
      env.DB.prepare("SELECT COUNT(*) AS n FROM (SELECT 1 FROM follows WHERE follower = ?1 LIMIT ?2)").bind(a.account_id, MAX_FOLLOWS)
    ]);
    if (blocked.results.length) throw new HttpError(403, "blocked");
    if ((count3.results[0]?.n ?? 0) >= MAX_FOLLOWS) throw new HttpError(429, "too_many_follows");
    await env.DB.batch([
      env.DB.prepare("INSERT INTO follows (follower, followee, created_at) VALUES (?1, ?2, ?3) ON CONFLICT DO NOTHING").bind(a.account_id, other, Date.now()),
      ...followActivity(env, other, a.account_id, true)
    ]);
    return json({ following: true });
  }
  const count2 = await env.DB.prepare("SELECT COUNT(*) AS n FROM (SELECT 1 FROM blocks WHERE blocker = ?1 LIMIT ?2)").bind(a.account_id, MAX_BLOCKS).first();
  if ((count2?.n ?? 0) >= MAX_BLOCKS) throw new HttpError(429, "too_many_blocks");
  await env.DB.batch([
    env.DB.prepare("INSERT INTO blocks (blocker, blocked, created_at) VALUES (?1, ?2, ?3) ON CONFLICT DO NOTHING").bind(a.account_id, other, Date.now()),
    // A block ends following both ways.
    env.DB.prepare("DELETE FROM follows WHERE (follower = ?1 AND followee = ?2) OR (follower = ?2 AND followee = ?1)").bind(a.account_id, other),
    ...blockActivity(env, a.account_id, other)
  ]);
  return json({ blocked: true });
}
function relationLimit(env, a, ip, now) {
  const lim = socialLimits(env);
  return limitAction(env, now, [
    [`rel:${a.account_id}`, lim.followsPerHour, 3600],
    [`rel:ip:${ip}`, lim.followsPerHourPerIp, 3600]
  ]);
}
async function unrelate(env, kind, a, other, ip, now) {
  if (!ID.test(other)) throw new HttpError(400, "bad_account");
  await relationLimit(env, a, ip, now);
  if (kind === "follows") {
    await env.DB.batch([
      env.DB.prepare("DELETE FROM follows WHERE follower = ?1 AND followee = ?2").bind(a.account_id, other),
      ...followActivity(env, other, a.account_id, false)
    ]);
    return json({ following: false });
  }
  await env.DB.prepare("DELETE FROM blocks WHERE blocker = ?1 AND blocked = ?2").bind(a.account_id, other).run();
  return json({ blocked: false });
}
async function listRelations(env, kind, a) {
  const sql = kind === "follows" ? "SELECT x.account_id, x.display_name FROM follows f JOIN accounts x ON x.account_id = f.followee WHERE f.follower = ?1 ORDER BY f.created_at DESC LIMIT ?2" : "SELECT x.account_id, x.display_name FROM blocks b JOIN accounts x ON x.account_id = b.blocked WHERE b.blocker = ?1 ORDER BY b.created_at DESC LIMIT ?2";
  const rows = await env.DB.prepare(sql).bind(a.account_id, kind === "follows" ? MAX_FOLLOWS : MAX_BLOCKS).all();
  return json({ accounts: rows.results.map((r) => ({ id: r.account_id, displayName: r.display_name })) });
}
async function cleanupSocial(env, now) {
  const stale = await env.DB.prepare(
    `SELECT photo_id, storage FROM (SELECT photo_id, storage FROM photos WHERE status = 'pending' AND created_at < ?1 ORDER BY created_at LIMIT ?3)
     UNION ALL
     SELECT photo_id, storage FROM (SELECT photo_id, storage FROM photos WHERE status = 'uploaded' AND created_at < ?2 ORDER BY created_at LIMIT ?3)`
  ).bind(now - 3600, now - 86400, CLEANUP_BATCH).all();
  await deletePhotos(env, stale.results);
  const removed = await env.DB.prepare(
    `SELECT p.post_id, p.photo_id, ph.storage FROM posts p LEFT JOIN photos ph ON ph.photo_id = p.photo_id
     WHERE p.status = 'removed' AND p.created_at < ?1 ORDER BY p.created_at LIMIT ?2`
  ).bind((now - 30 * 86400) * 1e3, CLEANUP_BATCH).all();
  await deletePhotos(env, removed.results.filter((r) => r.photo_id && r.storage).map((r) => ({ photo_id: r.photo_id, storage: r.storage })));
  const statements = [
    env.DB.prepare("DELETE FROM jobs WHERE rowid IN (SELECT rowid FROM jobs WHERE status = 'done' AND created_at < ?1 LIMIT ?2)").bind(now - 86400, CLEANUP_ROWS),
    env.DB.prepare("DELETE FROM jobs WHERE rowid IN (SELECT rowid FROM jobs WHERE status = 'failed' AND created_at < ?1 LIMIT ?2)").bind(now - 7 * 86400, CLEANUP_ROWS),
    // Jobs nobody claimed in time (the helper was away): they can never be claimed now.
    env.DB.prepare("DELETE FROM jobs WHERE rowid IN (SELECT rowid FROM jobs WHERE status IN ('queued', 'leased') AND created_at < ?1 LIMIT ?2)").bind(
      now - 7 * 86400,
      CLEANUP_ROWS
    ),
    env.DB.prepare("DELETE FROM comments WHERE rowid IN (SELECT rowid FROM comments WHERE status = 'removed' AND created_at < ?1 LIMIT ?2)").bind(
      (now - 30 * 86400) * 1e3,
      CLEANUP_ROWS
    ),
    expiredLinkCodes(env, now, CLEANUP_ROWS)
  ];
  if (removed.results.length) statements.unshift(...removePostsStatements(env, JSON.stringify(removed.results.map((r) => r.post_id))));
  await env.DB.batch(statements);
  return { photos: stale.results.length, posts: removed.results.length };
}
async function bearerMatches(req, secret) {
  if (!secret || secret.length < 32) return false;
  const m = /^Bearer (\S{32,512})$/.exec(req.headers.get("authorization") ?? "");
  if (!m) return false;
  return sameHex(await sha256Hex(m[1]), await sha256Hex(secret));
}

// src/links.ts
var LINK_ALPHABET = "23456789ABCDEFGHJKMNPQRSTUVWXYZ";
var LINK_CODE_LENGTH = 8;
var LINK_TTL_MS = 5 * 6e4;
var MAX_DEVICES = 10;
var MAX_DEVICE_NAME = 40;
var SMALL_BODY2 = 4096;
var HOUR = 3600;
var LINK_LIMITS = {
  /** New codes per hour, per account and per network. */
  linkCodesPerHour: 10,
  linkCodesPerHourPerIp: 30,
  /** Codes tried per hour, right or wrong, per device key and per network. */
  linkTriesPerHour: 10,
  linkTriesPerHourPerIp: 10,
  /** Failed tries per hour from everyone together: what makes guessing hopeless (see the top of this file). */
  linkFailuresPerHour: 1e3
};
var FAILURES = "link:fail";
function linkAccountFor(env, keyId) {
  return accountFor(env, keyId);
}
async function requireLinkAccount(env, keyId) {
  const a = await linkAccountFor(env, keyId);
  if (!a) throw new HttpError(403, "no_account");
  if (a.status !== "active" && a.status !== "unnamed") throw new HttpError(403, "account_suspended");
  return a;
}
async function handleLinks(req, env, secret, path, keyId, ip, now) {
  const m = req.method;
  if (path === "/links") {
    if (m === "POST") return makeCode(env, secret, keyId, ip, now);
    if (m === "GET") return listDevices(env, keyId);
    throw new HttpError(405, "method_not_allowed");
  }
  if (path === "/links/claim") {
    if (m === "POST") return claimCode(env, secret, keyId, await readJSON(req, SMALL_BODY2), ip, now);
    throw new HttpError(405, "method_not_allowed");
  }
  if (m !== "DELETE") throw new HttpError(405, "method_not_allowed");
  const id = path.slice("/links/".length);
  return id === "current" ? signOutHere(env, keyId) : signOutOther(env, keyId, id);
}
function newLinkCode() {
  const n = LINK_ALPHABET.length;
  const usable = 256 - 256 % n;
  let out = "";
  while (out.length < LINK_CODE_LENGTH) {
    for (const b of crypto.getRandomValues(new Uint8Array(16))) {
      if (b < usable && out.length < LINK_CODE_LENGTH) out += LINK_ALPHABET[b % n];
    }
  }
  return out;
}
function groupLinkCode(code) {
  return `${code.slice(0, 4)}-${code.slice(4)}`;
}
function normalizeLinkCode(raw) {
  if (typeof raw !== "string" || raw.length > 64) return null;
  const code = raw.normalize("NFKC").toUpperCase().replace(/[\s\p{Pd}\u2212]/gu, "");
  return code.length === LINK_CODE_LENGTH && [...code].every((c) => LINK_ALPHABET.includes(c)) ? code : null;
}
function linkCodeHash(secret, code) {
  return sha256Hex(`contrail-link:${secret}:${code}`);
}
function linkNetwork(ip) {
  if (!ip.includes(":") || ip.includes(".")) return ip;
  const [head, tail] = ip.toLowerCase().split("::");
  const groups = head ? head.split(":") : [];
  if (tail !== void 0) {
    const end = tail ? tail.split(":") : [];
    while (groups.length + end.length < 8) groups.push("0");
    groups.push(...end);
  }
  return groups.slice(0, 4).join(":") + "::/64";
}
async function makeCode(env, secret, keyId, ip, now) {
  const a = await requireLinkAccount(env, keyId);
  const keys = await env.DB.prepare("SELECT COUNT(*) AS n FROM account_keys WHERE account_id = ?1").bind(a.account_id).first();
  if ((keys?.n ?? 0) >= MAX_DEVICES) throw new HttpError(409, "too_many_devices");
  const lim = configured(env, LINK_LIMITS);
  await enforce(env.DB, now, [
    [`link:new:${a.account_id}`, lim.linkCodesPerHour, HOUR],
    [`link:new:ip:${linkNetwork(ip)}`, lim.linkCodesPerHourPerIp, HOUR]
  ]);
  const code = newLinkCode();
  const expiresAt = Date.now() + LINK_TTL_MS;
  const made = await env.DB.prepare(
    `INSERT INTO link_codes (account_id, code_hash, expires_at) SELECT account_id, ?3, ?4 FROM account_keys WHERE key_id = ?1 AND account_id = ?2
     ON CONFLICT (account_id) DO UPDATE SET code_hash = excluded.code_hash, expires_at = excluded.expires_at
     RETURNING 1 AS made`
  ).bind(keyId, a.account_id, await linkCodeHash(secret, code), expiresAt).first();
  if (!made) throw new HttpError(403, "no_account");
  return json({ code: groupLinkCode(code), expiresAt });
}
function cleanDeviceName(raw) {
  if (typeof raw !== "string") return null;
  const t = cleanText(raw.slice(0, 400).replace(/\s+/g, " "), 400);
  return t && [...t].slice(0, MAX_DEVICE_NAME).join("").trim();
}
async function claimCode(env, secret, keyId, body, ip, now) {
  const own = await linkAccountFor(env, keyId);
  if (own) throw own.status === "active" ? new HttpError(409, "already_has_account") : new HttpError(403, "account_suspended");
  const code = normalizeLinkCode(body.code);
  if (!code) throw new HttpError(404, "link_code_invalid");
  const lim = configured(env, LINK_LIMITS);
  await enforce(env.DB, now, [
    [`link:try:${keyId}`, lim.linkTriesPerHour, HOUR],
    [`link:try:ip:${linkNetwork(ip)}`, lim.linkTriesPerHourPerIp, HOUR],
    [FAILURES, lim.linkFailuresPerHour, HOUR]
  ]);
  const hash = await linkCodeHash(secret, code);
  const at = Date.now();
  const [added, , , live] = await env.DB.batch([
    env.DB.prepare(
      `INSERT INTO account_keys (key_id, account_id, kind, label, created_at)
       SELECT ?1, c.account_id, 'linked', ?2, ?3 FROM link_codes c JOIN accounts a ON a.account_id = c.account_id
       WHERE c.code_hash = ?4 AND c.expires_at > ?3 AND a.status = 'active'
         AND NOT EXISTS (SELECT 1 FROM account_keys WHERE key_id = ?1)
         AND (SELECT COUNT(*) FROM account_keys k WHERE k.account_id = c.account_id) < ?5
       RETURNING account_id`
    ).bind(keyId, cleanDeviceName(body.name), at, hash, MAX_DEVICES),
    env.DB.prepare("DELETE FROM link_codes WHERE code_hash = ?1 AND changes() = 1").bind(hash),
    env.DB.prepare("UPDATE rate SET count = MAX(0, count - 1) WHERE bucket = ?1 AND win = ?2 AND changes() = 1").bind(FAILURES, windowStart(now, HOUR)),
    env.DB.prepare(
      "SELECT 1 AS live FROM link_codes c JOIN accounts a ON a.account_id = c.account_id WHERE c.code_hash = ?1 AND c.expires_at > ?2 AND a.status = 'active'"
    ).bind(hash, at)
  ]);
  const account = await linkAccountFor(env, keyId);
  if (added.results.length && account) return json({ account: accountJSON(account) });
  if (account) throw new HttpError(409, "already_has_account");
  if (live.results.length) throw new HttpError(409, "too_many_devices");
  throw new HttpError(404, "link_code_invalid");
}
async function deviceId(keyId) {
  return (await sha256Hex(`contrail-device:${keyId}`)).slice(0, 16);
}
function deviceName(k) {
  return k.label ?? (k.kind === "device" ? "First device" : "Linked device");
}
async function keysOf(env, accountId) {
  const rows = await env.DB.prepare("SELECT key_id, kind, label, created_at FROM account_keys WHERE account_id = ?1 ORDER BY created_at, key_id LIMIT 50").bind(accountId).all();
  return Promise.all(rows.results.map(async (k) => ({ ...k, id: await deviceId(k.key_id) })));
}
async function listDevices(env, keyId) {
  const a = await requireLinkAccount(env, keyId);
  const keys = await keysOf(env, a.account_id);
  return json({ devices: keys.map((k) => ({ id: k.id, name: deviceName(k), kind: k.kind, createdAt: k.created_at, current: k.key_id === keyId })) });
}
function afterSignOut(env, accountId, goneKey) {
  const gone = "NOT EXISTS (SELECT 1 FROM account_keys WHERE key_id = ?2)";
  return [
    env.DB.prepare(`DELETE FROM link_codes WHERE account_id = ?1 AND ${gone}`).bind(accountId, goneKey),
    env.DB.prepare(`DELETE FROM push_tokens WHERE account_id = ?1 AND ${gone}`).bind(accountId, goneKey)
  ];
}
async function signOutOther(env, keyId, id) {
  const a = await requireLinkAccount(env, keyId);
  const target = (await keysOf(env, a.account_id)).find((k) => k.id === id);
  if (!target) throw new HttpError(404, "device_not_found");
  if (target.key_id === keyId) throw new HttpError(400, "use_sign_out");
  const asker = (await keysOf(env, a.account_id)).find((k) => k.key_id === keyId);
  if (asker?.kind !== "device") throw new HttpError(403, "first_device_only");
  const [gone] = await env.DB.batch([
    env.DB.prepare(
      "DELETE FROM account_keys WHERE key_id = ?1 AND account_id = ?2 AND EXISTS (SELECT 1 FROM account_keys WHERE key_id = ?3 AND account_id = ?2)"
    ).bind(target.key_id, a.account_id, keyId),
    ...afterSignOut(env, a.account_id, target.key_id)
  ]);
  if (!gone.meta.changes) throw new HttpError(404, "device_not_found");
  return json({ signedOut: true });
}
async function signOutHere(env, keyId) {
  const a = await requireLinkAccount(env, keyId);
  const [gone] = await env.DB.batch([
    env.DB.prepare(
      "DELETE FROM account_keys WHERE key_id = ?1 AND account_id = ?2 AND EXISTS (SELECT 1 FROM account_keys WHERE account_id = ?2 AND key_id <> ?1)"
    ).bind(keyId, a.account_id),
    // When the first device leaves, the oldest device left takes over signing others out.
    env.DB.prepare(
      "UPDATE account_keys SET kind = 'device' WHERE key_id = (SELECT key_id FROM account_keys WHERE account_id = ?1 ORDER BY created_at, key_id LIMIT 1) AND NOT EXISTS (SELECT 1 FROM account_keys WHERE account_id = ?1 AND kind = 'device')"
    ).bind(a.account_id),
    ...afterSignOut(env, a.account_id, keyId)
  ]);
  if (!gone.meta.changes) throw new HttpError(409, "last_device");
  return json({ signedOut: true });
}
function accountLinkDeletes(env, accountId) {
  return [env.DB.prepare("DELETE FROM link_codes WHERE account_id = ?1").bind(accountId)];
}
function expiredLinkCodes(env, now, max) {
  return env.DB.prepare("DELETE FROM link_codes WHERE account_id IN (SELECT account_id FROM link_codes WHERE expires_at <= ?1 LIMIT ?2)").bind(now * 1e3, max);
}

// src/early.ts
var EARLY_LIMITS = {
  earlyJoinsPerHourPerIp: 40,
  earlyJoinsPerDayPerIp: 150,
  /** All addresses together, so a flood of junk can't use up the database's daily writes. */
  earlyJoinsPerHour: 2e3,
  earlyRemovesPerHourPerIp: 20
};
var EARLY_TTL = 365 * 86400;
var EARLY_LIST_MAX = 5e3;
var PRICES = ["free", "low", "mid", "high"];
var CURRENCIES = ["INR", "USD"];
var HOUR2 = 3600;
function cleanEmail(raw) {
  if (typeof raw !== "string") return null;
  const email = raw.trim().toLowerCase();
  if (email.length > 254) return null;
  const m = /^([a-z0-9_][a-z0-9_.+'&=~-]{0,63})@((?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9-]{0,61}[a-z0-9])$/.exec(email);
  return m && !m[1].includes("..") && !m[1].endsWith(".") ? email : null;
}
async function handleEarly(req, env, url, now) {
  switch (`${req.method} ${url.pathname}`) {
    case "POST /v1/early":
      return await join(req, env, now);
    case "POST /v1/early/remove":
      return await remove(req, env, now);
    case "GET /v1/early/list":
      return await list(req, env);
    default:
      throw new HttpError(404, "not_found");
  }
}
async function join(req, env, now) {
  const body = await readJSON(req, 2048);
  if (body.nickname !== void 0 && body.nickname !== "") return json({ ok: true });
  const email = cleanEmail(body.email);
  if (!email) throw new HttpError(400, "bad_email");
  const price = body.price ?? null, currency = body.currency ?? null;
  if (price !== null && !PRICES.includes(price)) throw new HttpError(400, "bad_price");
  if (price !== null && price !== "free" && !CURRENCIES.includes(currency)) throw new HttpError(400, "bad_price");
  const lim = configured(env, EARLY_LIMITS), network = linkNetwork(clientIP(req));
  await enforce(env.DB, now, [
    [`early:ip:${network}`, lim.earlyJoinsPerHourPerIp, HOUR2],
    [`early:day:${network}`, lim.earlyJoinsPerDayPerIp, 24 * HOUR2],
    ["early:all", lim.earlyJoinsPerHour, HOUR2]
  ]);
  await env.DB.prepare(
    `INSERT INTO early_access (email, price, currency, created_at) VALUES (?1, ?2, ?3, ?4)
     ON CONFLICT (email) DO UPDATE SET price = excluded.price, currency = excluded.currency
     WHERE early_access.price IS NULL AND excluded.price IS NOT NULL`
  ).bind(email, price, price === null || price === "free" ? null : currency, now).run();
  return json({ ok: true });
}
async function remove(req, env, now) {
  const email = cleanEmail((await readJSON(req, 2048)).email);
  if (!email) throw new HttpError(400, "bad_email");
  await enforce(env.DB, now, [[`early:rm:${linkNetwork(clientIP(req))}`, configured(env, EARLY_LIMITS).earlyRemovesPerHourPerIp, HOUR2]]);
  await env.DB.prepare("DELETE FROM early_access WHERE email = ?1").bind(email).run();
  return json({ ok: true });
}
async function list(req, env) {
  if (!env.EARLY_LIST_KEY) throw new HttpError(404, "not_found");
  if (!await bearerMatches(req, env.EARLY_LIST_KEY)) throw new HttpError(401, "unauthorized");
  const [groups, people2] = await env.DB.batch([
    env.DB.prepare("SELECT price, currency, COUNT(*) AS people FROM early_access GROUP BY price, currency"),
    env.DB.prepare("SELECT email, price, currency, created_at AS joinedAt FROM early_access ORDER BY created_at DESC, email LIMIT ?1").bind(EARLY_LIST_MAX)
  ]);
  const answers = groups.results;
  return json({ count: answers.reduce((n, a) => n + a.people, 0), answers, people: people2.results });
}
async function cleanupEarly(env, now) {
  try {
    await env.DB.prepare("DELETE FROM early_access WHERE created_at < ?1").bind(now - EARLY_TTL).run();
    return true;
  } catch (e) {
    console.warn("early access clean-up skipped:", e instanceof Error ? e.message : String(e));
    return false;
  }
}

// src/modqueue.ts
async function handleMod(req, env, url) {
  const path = url.pathname.slice("/v1/mod".length);
  if (path === "/queue" && req.method === "GET") return queue(env, url);
  if (path === "/review" && req.method === "POST") return review(env, await readJSON(req, 4096), url.origin);
  if (path === "/suspend" && req.method === "POST") return suspend(env, await readJSON(req, 4096));
  throw new HttpError(404, "not_found");
}
var QUEUE_PAGE = 50;
var MAX_QUEUE_PAGE = 100;
async function reportsFor(env, kind, targets) {
  const out = /* @__PURE__ */ new Map();
  if (targets.length === 0) return out;
  const rows = await env.DB.prepare(
    "SELECT target, reason, note, created_at FROM reports WHERE resolved = 0 AND kind = ?1 AND target IN (SELECT value FROM json_each(?2)) ORDER BY created_at LIMIT 2000"
  ).bind(kind, JSON.stringify(targets)).all();
  for (const r of rows.results) {
    const list2 = out.get(r.target) ?? [];
    list2.push({ reason: r.reason, note: r.note, createdAt: r.created_at });
    out.set(r.target, list2);
  }
  return out;
}
async function queue(env, url) {
  const q = url.searchParams;
  const n = Math.min(MAX_QUEUE_PAGE, Math.max(1, Math.floor(Number(q.get("limit") ?? QUEUE_PAGE)) || QUEUE_PAGE));
  const postsAfter = parseCursor(q.get("postsAfter"));
  const commentsAfter = parseCursor(q.get("commentsAfter"));
  const accountsAfter = q.get("accountsAfter");
  if (q.get("postsAfter") && !postsAfter || q.get("commentsAfter") && !commentsAfter) throw new HttpError(400, "bad_cursor");
  if (accountsAfter !== null && !/^[A-Za-z0-9_-]{22}$/.test(accountsAfter)) throw new HttpError(400, "bad_cursor");
  const [posts, comments, accounts] = await env.DB.batch([
    env.DB.prepare(
      `SELECT p.post_id, p.author, a.display_name, p.caption, p.photo_id, p.flight_number, p.dep, p.arr, p.held_reason, p.created_at
       FROM posts p JOIN accounts a ON a.account_id = p.author
       WHERE p.status = 'held' AND (p.created_at, p.post_id) > (?1, ?2) ORDER BY p.created_at, p.post_id LIMIT ?3`
    ).bind(postsAfter?.t ?? -1, postsAfter?.id ?? "", n),
    env.DB.prepare(
      `SELECT c.comment_id, c.post_id, c.author, a.display_name, c.body, c.created_at
       FROM comments c JOIN accounts a ON a.account_id = c.author
       WHERE c.status = 'held' AND (c.created_at, c.comment_id) > (?1, ?2) ORDER BY c.created_at, c.comment_id LIMIT ?3`
    ).bind(commentsAfter?.t ?? -1, commentsAfter?.id ?? "", n),
    // Accounts with open reports, by id, through the reports primary key (kind, target, reporter).
    env.DB.prepare(
      `SELECT r.target, a.display_name, a.status, p.bio, p.avatar_photo_id, ph.status AS avatar_status, MIN(r.created_at) AS first_report
       FROM reports r JOIN accounts a ON a.account_id = r.target LEFT JOIN profiles p ON p.account_id = r.target
       LEFT JOIN photos ph ON ph.photo_id = p.avatar_photo_id
       WHERE r.kind = 'account' AND r.resolved = 0 AND r.target > ?1 GROUP BY r.target ORDER BY r.target LIMIT ?2`
    ).bind(accountsAfter ?? "", n)
  ]);
  const postRows = posts.results;
  const commentRows = comments.results;
  const postReports = await reportsFor(env, "post", postRows.map((p) => p.post_id));
  const commentReports = await reportsFor(env, "comment", commentRows.map((c) => c.comment_id));
  const accountRows = accounts.results;
  const accountReports = await reportsFor(env, "account", accountRows.map((a) => a.target));
  const lastAccount = accountRows[accountRows.length - 1];
  const lastPost = postRows[postRows.length - 1];
  const lastComment = commentRows[commentRows.length - 1];
  return json({
    posts: postRows.map((p) => ({
      id: p.post_id,
      author: { id: p.author, displayName: p.display_name },
      caption: p.caption,
      hasPhoto: Boolean(p.photo_id),
      flight: p.flight_number ? `${p.flight_number} ${p.dep}-${p.arr}` : null,
      heldBecause: p.held_reason,
      createdAt: p.created_at,
      reports: postReports.get(p.post_id) ?? []
    })),
    comments: commentRows.map((c) => ({
      id: c.comment_id,
      postId: c.post_id,
      author: { id: c.author, displayName: c.display_name },
      text: c.body,
      createdAt: c.created_at,
      reports: commentReports.get(c.comment_id) ?? []
    })),
    nextPosts: postRows.length === n && lastPost ? `${lastPost.created_at}_${lastPost.post_id}` : null,
    accounts: accountRows.map((a) => ({
      id: a.target,
      displayName: a.display_name,
      suspended: a.status !== "active",
      bio: a.bio ?? "",
      hasAvatar: Boolean(a.avatar_photo_id),
      avatarHeld: a.avatar_status === "held",
      firstReportAt: a.first_report,
      reports: accountReports.get(a.target) ?? []
    })),
    nextComments: commentRows.length === n && lastComment ? `${lastComment.created_at}_${lastComment.comment_id}` : null,
    nextAccounts: accountRows.length === n && lastAccount ? lastAccount.target : null
  });
}
async function review(env, body, origin) {
  const { kind, id, action } = body;
  if (kind === "account") return reviewAccount(env, id, action, origin);
  if (kind !== "post" && kind !== "comment") throw new HttpError(400, "bad_kind");
  if (typeof id !== "string") throw new HttpError(400, "bad_id");
  if (action !== "approve" && action !== "remove") throw new HttpError(400, "bad_action");
  const resolve = env.DB.prepare("UPDATE reports SET resolved = 1 WHERE kind = ?1 AND target = ?2").bind(kind, id);
  if (kind === "post") {
    const p = await env.DB.prepare("SELECT photo_id FROM posts WHERE post_id = ?1").bind(id).first();
    if (!p) throw new HttpError(404, "not_found");
    if (action === "approve") {
      await env.DB.batch([env.DB.prepare("UPDATE posts SET status = 'visible', held_reason = NULL WHERE post_id = ?1").bind(id), resolve]);
    } else {
      if (p.photo_id) await deletePhoto(env, p.photo_id);
      await env.DB.batch([env.DB.prepare("UPDATE posts SET status = 'removed', photo_id = NULL, held_reason = NULL WHERE post_id = ?1").bind(id), resolve]);
    }
  } else {
    const c = await env.DB.prepare("SELECT post_id FROM comments WHERE comment_id = ?1").bind(id).first();
    if (!c) throw new HttpError(404, "not_found");
    await env.DB.batch([
      env.DB.prepare("UPDATE comments SET status = ?2 WHERE comment_id = ?1").bind(id, action === "approve" ? "visible" : "removed"),
      resolve,
      recountComments(env, c.post_id)
    ]);
  }
  return json({ reviewed: true, action });
}
async function reviewAccount(env, id, action, origin) {
  if (typeof id !== "string") throw new HttpError(400, "bad_id");
  if (action !== "approve" && action !== "clear") throw new HttpError(400, "bad_action");
  const p = await env.DB.prepare("SELECT a.account_id, p.avatar_photo_id FROM accounts a LEFT JOIN profiles p ON p.account_id = a.account_id WHERE a.account_id = ?1").bind(id).first();
  if (!p) throw new HttpError(404, "not_found");
  const resolve = env.DB.prepare("UPDATE reports SET resolved = 1 WHERE kind = 'account' AND target = ?1").bind(id);
  if (action === "approve") {
    await env.DB.batch([
      env.DB.prepare("UPDATE photos SET status = 'attached' WHERE photo_id = ?1 AND status = 'held'").bind(p.avatar_photo_id ?? ""),
      resolve
    ]);
    return json({ reviewed: true, action, cleared: [] });
  }
  const unlink = await env.DB.batch([
    env.DB.prepare("UPDATE profiles SET avatar_photo_id = NULL, bio = '' WHERE account_id = ?1 AND avatar_photo_id IS ?2").bind(id, p.avatar_photo_id),
    resolve
  ]);
  if (p.avatar_photo_id && (unlink[0]?.meta?.changes ?? 0) > 0) {
    await deletePhoto(env, p.avatar_photo_id);
    await forgetCachedPhoto(origin, p.avatar_photo_id);
  }
  return json({ reviewed: true, action, cleared: ["avatar", "bio"] });
}
async function suspend(env, body) {
  const { accountId, suspended } = body;
  if (typeof accountId !== "string" || typeof suspended !== "boolean") throw new HttpError(400, "bad_request");
  const r = await env.DB.prepare("UPDATE accounts SET status = ?2 WHERE account_id = ?1").bind(accountId, suspended ? "banned" : "active").run();
  if ((r.meta.changes ?? 0) === 0) throw new HttpError(404, "not_found");
  return json({ accountId, suspended });
}

// src/shareLand.ts
var LAND_JSON = '{"v":1,"unit":0.05,"rings":[[3600,-323,-9,-10,0,-2,8,5,0,-5,-11,-1,-4,2,-10,-6,-4,4,2,4,28,9],[2864,-239,-2,-7,6,-7,7,-34,4,-2,10,4,4,-5,13,-9,3,-29,6,-10,3,0,5,-15,-2,-12,6,-6,1,-9,15,-8,5,0,7,-7,20,-11,3,-4,-4,-2,10,-10,10,-27,2,1,4,-3,-1,5,3,3,9,-8,0,3,2,0,4,-21,6,-7,14,-6,21,-27,0,-5,5,-5,-1,-25,10,-21,0,-8,-11,-38,-2,-18,-8,-12,-2,-8,-6,-6,-7,-3,-10,-14,0,-7,-4,-1,3,-1,-8,-9,-1,-10,-12,-17,-5,-34,-9,-4,-32,-4,-21,-14,-13,-2,3,-3,2,1,-1,-6,-5,6,-4,-1,-3,5,-8,2,3,3,-1,3,-4,0,-7,-5,-5,3,4,0,4,5,-4,4,-10,-5,5,-1,-22,-12,-22,8,-15,3,-5,-2,-9,5,-12,4,-12,13,1,12,-2,6,-16,15,7,0,0,4,-16,-5,-6,1,6,12,0,5,-8,12,-8,-20,-16,-2,2,7,8,0,2,15,9,11,-2,8,3,2,-4,10,0,-4,-11,-17,-16,-8,-11,-12,1,-7,-3,3,-3,-2,-11,7,2,2,5,-2,-5,13,-10,14,-8,2,-4,8,3,0,0,4,-12,7,-9,0,-9,5,-11,-1,-21,10,-44,-4,-33,-11,-28,-1,-23,-12,-10,-2,-15,-18,-27,-2,-2,3,-13,0,-31,-2,-8,-8,-11,-3,-21,-11,-27,1,-10,4,-9,7,-11,4,0,15,7,-3,7,9,0,30,-12,23,-5,28,-14,21,-2,15,-17,23,2,-1,1,3,5,-9,5,1,0,3,-9,13,1,2,5,-5,0,-6,3,3,3,-6,2,-2,2,2,0,9,-16,28,2,12,5,9,1,10,-2,5,6,15,3,0,0,-12,5,3,6,11,15,6,25,17,14,-1,27,9,7,5,10,-1,28,9,7,6,10,16,10,8,-4,13,4,8,12,12,12,-21,1,9,5,-1,1,4,-8,8,3,2,-1,4,3,0,2,-4,4,3,14,-3,-7,2,5,9,-3,-2,-2,4,1,5,2,0,3,5,7,-4,0,3,-3,0,-1,3,4,3,6,-2,-3,8,8,4,1,5,0,-6,3,2,2,-3,2,2,1,10,4,-3,3,3,3,-3,7,8,11,-6,15,-13,-3,-13,2,2,2,-1,-1,6,8,5,9,-3,3,-5,1,6,8,-6,0,6,4,0,-5,4,2,2,-6,3,6,8,3,9,8,5,-2,7,5,5,4,1,0,4,5,-2,0,4,9,6,3,-5,16,2,3,-2,2,3,4,1,-1,9,-3,3,-9,1,-5,3,3,2,4,-2,4,2,7,-6,5,2,5,-6,24,-7,7,1,6,-4,3,0,14,7,-4,-7,5,1,3,-5,3,-1,0,6,6,4,8,-8,-8,-9,1,-4,-3,-5,-3,2,-7,-3,0,-13,-11,-16,1,-3,17,-13,8,-3,2,-4,4,0,14,-7,11,-9,15,-4,5,-9,16,-7,9,1,7,5,11,27,5,20,-4,25,4,11,-1,6,6,3,-4,9,3,7,2,-1,4,22,6,5,3,-1,-1,-2,6,-9,0,-10,7,-3],[3566,-347,6,-6,1,-9,-14,-3,-13,3,-1,5,5,6,6,3,10,1],[3284,-405,20,-10,9,-10,26,-17,0,-4,-10,1,-30,19,-16,16,-2,7,3,-2],[2555,17,3,0,6,11,10,3,0,-9,-8,-4,-1,-3,13,-11,-18,5,-2,-3,2,-11,9,-13,-8,4,-7,9,0,11,-3,6,1,5,-3,6,4,14,8,7,-3,-7,2,-3,0,-7,-7,-7,2,-3],[1384,-982,8,3,1,-3,-5,-2,3,-1,15,4,5,-3,-3,-5,-5,2,-8,-2,5,-3,5,1,-3,-3,-19,3,-6,-3,-1,1,1,16,4,4,2,-4,-2,-3,3,-2],[1267,1614,-17,2,32,4,4,3,17,0,6,-4,-42,-5],[1159,1602,-12,1,-5,7,43,-3,-17,-1,-9,-4],[-509,1418,1,-5,-16,-4,-8,2,-29,-1,9,8,20,0,16,3,7,-3],[3195,-185,4,-4,8,1,9,-9,-19,1,-5,5,0,5,3,1],[2346,169,-2,-2,1,2,2,5,37,36,2,9,5,7,0,-7,3,-9,-7,-3,-3,-6,-8,-3,-7,-13,-23,-16],[2450,232,7,0,1,-3,5,2,-1,-5,-7,-10,-16,-7,3,24,-4,4,3,1,9,-6],[2463,181,-3,0,-3,5,-6,4,-3,6,1,3,8,3,-1,8,4,8,5,2,5,-2,1,-2,-8,-19,0,-5,3,-7,-3,-4],[2491,227,8,0,2,-3,-1,-8,5,-10,-2,-2,-3,3,1,-6,-5,2,-1,15,-6,0,-3,12,5,-3],[2505,251,6,-7,-1,-12,5,-11,-10,2,-6,7,1,5,-11,8,-2,5,-1,3,19,0],[2414,270,10,-1,6,-6,1,-10,-3,-7,-3,-2,-6,5,-6,14,-6,5,1,2,6,0],[3119,-134,-5,-3,-7,3,-3,8,-9,7,0,10,7,-3,7,-11,7,-5,3,-6],[3059,-95,-1,-2,-3,4,-2,10,-7,11,-31,17,2,4,24,-14,19,-17,3,-5,-4,-8],[2771,-165,-5,-3,-13,0,9,17,13,3,5,-6,-9,-11],[2595,-57,16,-6,6,-8,-1,-6,-19,10,-7,0,-1,-2,-12,4,-7,-4,-7,6,-5,-7,0,6,6,7,31,0],[2537,-62,8,-7,0,-4,-6,-2,-8,0,-10,7,1,6,15,0],[2456,-172,-35,-7,-10,3,-13,-1,-2,3,2,6,14,3,17,-7,10,3,7,-4,11,7,1,2,-3,0,2,2,3,-5,-4,-5],[2400,-188,6,-5,5,-1,5,-8,-7,-4,-17,11,-11,2,-2,3,5,2,16,0],[2365,-166,7,0,2,-2,5,2,3,-9,-13,-2,-1,4,-4,-4,-14,-3,-9,-2,-5,2,1,9,6,4,8,-2,5,-5,3,-1,6,3,-9,5,-1,4,7,1,3,-4],[2333,-172,-3,-4,2,-2,-15,2,5,1,-1,6,7,5,6,-3,-1,-5],[2309,-163,5,-5,-11,-9,-2,6,-9,3,-3,5,10,-1,4,3,6,-2],[2121,-33,6,-16,9,-2,-4,-7,1,-3,-13,4,-4,13,-13,3,6,10,3,0,2,-4,0,4,4,1,3,-3],[452,1172,14,-3,-19,-5,-7,-5,4,4,-6,2,2,3,-3,2,15,2],[432,1572,9,0,5,-7,23,-2,-7,-3,36,-5,-42,-9,-7,0,5,5,-35,-2,-2,2,7,1,9,6,-12,3,-10,6,0,1,-6,2,27,2],[1243,1617,-1,-5,-21,-4,-28,1,-7,2,8,6,49,0],[949,1617,20,-1,5,-3,-20,2,-31,-6,-4,2,-21,1,51,5],[1006,1619,28,-5,-58,-7,-2,-1,5,-1,1,-2,-25,-1,-2,0,5,3,-18,-1,-7,2,25,5,24,-1,3,6,21,3],[1005,1384,-1,-3,-2,1,-10,-5,-14,-2,-9,1,-3,5,2,6,11,3,26,-6],[1209,1399,0,-4,-16,-1,-3,3,-11,1,-10,7,12,4,28,-10],[1413,1462,-15,0,2,5,7,3,13,0,13,-5,-20,-3],[1854,1594,-11,0,-22,6,22,1,33,-3,-22,-4],[2268,1488,-12,-6,-26,5,8,0,4,4,26,-3],[2820,1480,-12,-2,-4,2,-2,4,17,1,3,-2,-2,-3],[477,711,6,1,-1,-2,4,-3,29,0,1,-5,10,4,-3,-6,-27,-1,-7,4,-17,2,-1,6,4,2,2,-2],[468,779,2,-3,13,-3,3,-9,5,-1,1,-3,-5,0,-6,8,-8,1,-8,7,-7,1,7,4,3,-2],[689,712,-10,-6,2,-6,-7,-1,-14,-8,-11,4,-3,4,0,3,12,2,1,4,13,-1,17,5],[381,1157,-5,-3,0,-4,2,-2,-15,-10,3,4,-4,3,1,6,8,6,7,1,3,-1],[251,1116,-7,-7,4,-3,-6,-2,-1,-8,-4,-1,-4,9,-7,0,-6,10,6,1,7,4,1,-4,2,-1,1,5,7,3,8,-1,-1,-5],[213,1112,3,-6,0,-3,-3,-2,-13,2,-3,4,0,3,16,2],[63,796,6,-2,-8,-8,-7,5,-4,-1,-3,1,11,7,6,1,-1,-3],[-2411,-1475,6,-5,-15,-3,0,-4,-26,-1,-13,2,4,2,-3,2,5,3,-14,2,7,4,49,-2],[-2527,-1466,12,-2,10,-5,-12,-1,1,-2,25,1,10,-3,-2,-1,7,-3,-1,-3,-25,1,-23,6,-7,5,-12,-1,-5,5,4,3,18,0],[-1323,-1602,-33,11,36,-1,8,-3,2,-4,-13,-3],[-1157,-1281,7,2,6,-5,-4,-2,2,-1,-18,0,-2,1,6,1,-3,3,-6,0,3,4,9,2,0,-5],[-1264,-1289,-2,-2,9,0,-18,-6,-10,3,15,9,5,-1,1,-3],[-1474,-1413,3,-1,-3,-2,-16,-3,-33,-4,-7,3,5,3,22,2,4,3,7,-4,4,4,14,-1],[-1500,-1395,11,-3,-4,-5,-23,2,2,3,14,3],[-1962,-1438,-1,-4,5,0,2,4,4,0,3,-2,-3,-2,5,-2,10,7,14,-1,-17,-6,28,3,0,-7,-10,-1,1,-3,-47,1,-78,9,42,5,8,-4,24,6,10,-3],[-1487,-1462,-6,-4,6,-3,-4,-3,-27,5,-4,4,17,2,-10,3,7,2,21,-2,3,-2,-3,-2],[-1360,-1349,-16,-6,-7,5,15,13,11,5,3,-2,-5,-3,0,-4,5,-2,-11,-4,5,-2],[-3600,1431,31,0,18,-6,1,-2,-6,-2,-32,-3,7186,2,-22,-4,-2,6,24,8,-7198,1],[-1177,-1025,8,-1,-1,-4,5,-1,0,3,7,0,2,-2,-3,-2,3,-1,-1,-1,-17,-5,1,-3,-11,2,3,-3,-6,-1,-1,-2,-3,1,-2,2,2,5,10,4,-1,4,5,5],[-742,-1081,8,-1,1,-3,6,0,6,-6,3,0,0,-3,2,-1,-6,-2,-16,10,-22,7,18,-1],[-1475,-867,-13,2,4,7,3,22,10,-2,3,-6,-3,-2,2,-3,-7,-3,7,-7,-6,-4,0,-4],[-1206,-1029,21,0,-13,-10,-7,-1,-5,-4,-9,3,14,6,-7,1,7,1,-6,6,5,-2],[-1490,-983,1,-11,-3,-6,-3,0,-3,5,4,7,-5,-3,-2,-6,-10,1,1,4,3,-1,1,3,-3,3,7,2,-2,2,5,4,1,4,7,0,1,-8],[-1460,-896,-5,-1,-3,2,-1,2,4,6,9,-3,-4,-6],[-1236,982,-25,3,-29,13,7,1,26,-5,21,-8,2,-3,-2,-1],[-1222,919,5,1,-4,-2,0,-4,6,1,6,4,-6,0,9,7,1,-2,8,-1,-2,-3,2,-1,-16,-7,-13,-1,-3,3,1,9,11,13,7,4,3,-5,-3,-10,-12,-6],[-3429,1273,20,1,18,-7,17,-1,-3,-3,-10,0,-7,-4,-3,4,-20,6,-16,-2,-3,3,1,4,6,-1],[-3323,1208,8,-2,3,-8,-11,-3,-20,5,-6,4,26,4],[-3270,1100,8,-7,-19,-1,-11,-4,-4,0,-2,3,8,7,14,3,6,-1],[-1545,369,18,-6,3,-5,-13,1,-2,-2,-3,1,-2,-4,-11,4,-6,5,-5,1,0,3,9,3,12,-1],[-1323,369,10,-1,1,-3,-7,-5,-25,0,-1,7,2,3,20,-1],[-3058,1156,9,1,-1,-3,6,-2,-4,-3,-11,1,5,-3,-21,-6,2,-2,-6,-4,-2,1,5,4,-9,3,-3,-1,4,-2,-3,-2,-7,9,3,4,9,2,8,-7,-3,7,3,0,-4,3,1,1,7,-2,6,1,1,3,6,-1,-1,-2],[-3048,1167,9,-1,-3,-3,-3,2,-1,-2,-5,0,-8,-3,-9,2,13,4,-2,2,9,-1],[-2620,1110,-4,-6,-4,2,-1,2,-6,-5,-2,4,4,5,0,5,8,2,5,-4,0,-5],[-2671,1127,7,-1,2,-4,10,-4,9,-8,-7,2,-3,-3,5,1,5,-4,-1,-2,4,0,0,-9,-11,4,-1,4,-4,-2,-6,6,3,1,-2,4,-13,4,9,2,-2,3,-8,-2,4,4,0,4],[-2667,1140,7,-1,1,-5,-2,-2,-6,5,4,-6,-7,-2,-3,1,-1,6,-6,4,13,0],[-2699,1147,6,-12,-1,-11,-6,6,3,3,-10,3,3,5,-5,4,-7,-5,0,6,7,5,10,-4],[-2694,1163,9,0,9,-10,-10,8,7,-9,1,-5,-11,-6,-3,2,2,7,-3,3,-6,14,5,-4],[-2715,1165,3,-2,-2,-2,2,-1,5,2,8,-2,0,-4,-8,-1,7,-1,1,-4,-12,3,-3,-5,-4,1,-13,10,5,5,3,-2,8,3],[-2571,1059,1,-9,-4,-4,-1,9,-3,-2,-6,7,3,6,8,-4,2,-3],[-2653,1083,7,-1,3,-3,-8,-6,7,1,1,7,10,2,-7,-18,-10,-1,-5,2,6,1,-8,3,-5,10,1,3,8,0],[-2635,1064,2,-6,-6,0,10,-4,-3,-2,7,-4,-1,-2,3,0,-1,-3,-19,13,-2,2,2,2,-8,3,16,1],[-1276,929,2,2,11,-3,23,0,-11,-4,0,-4,-9,1,2,1,-3,2,1,2,-4,-3,-9,2,-2,3,-7,0,-1,4,-5,1,8,8,-2,-5,6,-7],[-1450,820,12,1,-26,-8,-17,0,10,5,18,2,8,3,-5,-3],[3038,-86,4,2,6,-3,-1,-9,-7,-5,3,-6,-1,-2,-12,-2,-5,-7,-16,-7,-16,-1,-5,4,-6,0,-15,9,2,4,28,-1,2,1,3,9,2,-10,11,0,4,2,8,9,6,1,-1,14,6,-2],[2546,-168,-16,-10,-22,-8,-19,-17,-12,-4,-5,2,2,3,-2,3,2,7,6,5,18,8,6,6,35,7,7,-2],[2901,-816,5,1,20,-8,8,1,3,-1,3,3,9,0,10,4,5,-1,3,-27,-3,5,-4,-6,-2,-8,2,-10,-4,-1,-3,4,3,1,-5,2,-2,-4,-3,5,-1,-8,-5,1,2,-3,-5,-6,-16,1,-1,3,4,2,-7,0,-7,7,-6,14,5,-5,1,3,-3,4,-2,-1,0,4,-10,12,-2,8,1,7,7,-3],[1931,1622,26,-7,-15,-3,-1,-1,7,-5,-5,-1,-70,-5,-42,7,26,5,8,4,-13,0,15,5,30,2,6,2,13,1,15,-4],[1953,1603,7,-3,-7,-3,0,-2,14,3,5,3,14,-1,15,-4,-5,-3,-2,-7,-13,0,17,-6,-9,-3,-31,-1,-47,6,-11,-1,-16,7,-23,2,39,12,53,1],[2058,1585,-10,-8,11,4,17,2,13,-5,14,-2,3,-6,-11,-3,-39,-3,-32,0,-22,-5,-16,2,14,6,8,8,11,1,-2,3,4,3,11,5,13,-2,-1,2,4,2,13,-2,-3,-2],[2801,1517,15,-4,3,1,1,5,10,4,23,-6,21,0,33,-6,-11,-3,-1,-1,3,-2,-18,-4,-17,1,-7,3,-2,4,6,4,-1,1,-13,0,-4,-1,2,-5,19,-9,-14,-3,-9,4,-35,-3,-11,2,-12,-6,-20,3,-22,9,0,2,6,0,-1,8,9,0,-4,3,2,2,24,4,25,-7],[2844,1478,23,-7,2,-6,-75,3,14,2,14,7,22,1],[2936,1507,33,1,3,-3,44,-2,-4,-5,-15,-2,-31,0,-43,8,6,7,6,-1,1,-3],[3465,-699,4,2,0,-2,13,-4,1,-3,3,1,6,-11,-4,0,8,-10,-2,-11,12,-3,2,-4,3,0,-3,13,1,1,6,-5,7,-18,23,-7,15,9,11,-3,-6,-17,-5,-3,-2,-11,-8,4,-8,-3,-3,-7,3,-2,-5,-10,-17,-21,-14,-8,-3,4,-5,0,-1,4,-4,-2,10,14,1,8,-4,5,-21,9,-4,4,2,3,14,6,5,19,3,2,-7,14,3,-2,4,2,-3,3,-7,0,-5,9,4,-2,0,7,-7,3,-3,4,5,-9,-1,-1,-14,17,5,5,-5,-4,-6,6,2,4,-10,11,7,0,-2,-2,6,-8],[3462,-826,17,8,-3,-7,4,5,6,0,-5,-5,6,3,-6,-7,2,-2,-1,-2,4,-2,-22,-25,-12,-5,3,-2,-4,-2,10,-5,0,-4,-11,1,2,2,-2,0,-4,-2,-5,3,3,-4,-19,-7,-2,-13,-3,0,2,-3,-8,-13,2,-3,-9,-3,-13,-11,-12,-2,-14,1,-3,4,-8,1,-6,4,-14,-2,-3,2,4,4,-3,-2,-1,3,-4,-1,0,3,10,2,-4,1,4,2,-5,0,1,3,2,0,-1,2,6,-2,-1,2,3,0,-4,4,4,0,-2,2,5,3,1,-2,0,3,5,3,4,0,-1,3,10,8,17,4,-1,2,14,5,8,8,3,-1,-2,2,9,1,4,7,2,-3,0,3,5,5,4,13,9,5,6,16,8,5,6,0,-4,-1,-1,-2,6,-4,2,-9],[2520,186,4,0,2,-7,-3,-7,4,-2,2,-6,3,-19,-8,-8,0,-11,-8,21,-2,-2,-6,-11,4,-5,1,-9,-6,-8,-2,9,-6,-3,-17,10,-2,12,4,8,-11,8,-3,0,-2,-8,-6,6,-5,-3,-1,3,-4,1,-9,-16,-5,2,7,18,13,4,4,7,7,4,8,-5,-1,-8,8,4,4,7,7,-1,2,8,6,-2,1,4,6,-1,-1,15,11,-9],[2422,372,15,-6,8,3,-2,-16,7,-11,-7,-18,-11,-5,0,-6,-4,-7,6,-11,-1,-3,2,-9,9,-4,0,4,9,3,6,-2,3,-9,4,2,0,4,10,-4,0,-3,-5,-1,5,-8,0,-3,7,-1,-2,-10,-3,3,1,4,-13,3,-3,8,-11,9,-3,0,4,-10,-1,-4,-4,6,-12,9,-9,-6,-10,5,-4,-2,-1,8,7,9,-7,5,0,-8,-3,-1,-4,7,-3,1,-7,28,2,2,6,-6,4,1,0,31,5,17,10,2],[2669,-15,13,-2,-1,-3,4,-7,-3,-7,2,-12,5,-11,1,5,3,1,1,-8,3,1,1,-6,4,-3,8,0,15,15,3,7,13,3,2,1,-1,4,16,7,38,-17,16,-2,3,-3,9,-1,27,-11,19,-5,11,-7,9,-1,12,-10,5,-1,8,-8,0,-12,33,-11,8,-7,0,-8,-14,0,-3,-4,6,-11,18,-13,2,-9,4,-3,3,-7,12,0,1,-9,15,-4,-5,-2,2,-4,20,-5,-8,-1,4,-4,-7,-3,-11,6,-40,6,-15,13,-1,7,-6,2,-12,17,-31,11,-7,-4,-10,6,6,-10,-9,-1,2,-4,-22,-2,-6,2,5,-3,13,-2,6,-6,-1,-4,-14,-8,-8,4,-22,-1,-23,20,2,6,-3,-4,-11,-2,-3,4,-6,-5,-2,2,5,11,-7,7,9,1,-7,1,-5,4,5,2,-8,10,-3,8,2,2,-4,1,3,2,-5,0,-1,5,-15,10,-26,8,-16,2,-10,7,0,3,4,0,-13,0,-2,3,-4,0,-5,6,3,9,-3,-1,-1,-5,-3,-1,-2,-10,-3,-3,-6,-1,-4,8,2,3,-2,5,-15,9,5,3,9,-2,10,7,10,-3,4,4,-2,2,2,4,-19,-3,-13,0,-6,5,-1,9,-19,3,5,11,25,10,19,-8],[2498,20,-9,-11,-14,-3,-10,1,-5,3,-40,-1,-8,2,-8,-6,-4,-9,1,-7,12,-16,10,0,9,10,7,-2,7,4,12,0,-1,2,6,2,6,-5,-1,-4,-10,2,-13,-13,-12,-7,-6,0,19,-20,2,-6,-3,-8,9,-10,3,1,0,-7,-15,-3,-1,-6,-9,2,-2,3,2,10,-14,12,3,7,0,8,-8,2,-8,-6,4,-15,-1,-18,-2,-11,3,-9,-10,0,-5,-2,-3,2,-4,6,5,25,-3,11,-11,0,-2,16,6,4,4,11,0,11,4,10,4,4,3,-3,-3,15,11,21,7,-2,5,8,5,2,10,-6,17,-1,8,-3,4,2,16,-2,9,3,14,14,5,-4,-7,-10],[2147,-120,6,-4,14,-2,7,-10,35,-3,8,11,7,-6,7,1,11,-5,9,-1,5,-7,0,-5,4,-2,21,0,7,-3,0,-12,4,-7,-27,9,-11,-2,-24,2,-18,3,-26,9,-22,-2,-18,7,-17,2,1,6,-11,4,-14,0,0,2,2,2,3,-3,11,18,16,-4,4,4,6,-2],[1930,105,21,-1,14,-16,1,-6,29,-18,16,-20,7,-5,-1,6,4,0,9,-11,6,-2,6,-5,6,-10,11,-4,1,-5,-9,-4,16,6,6,-4,3,-5,-7,-5,0,-8,5,-6,14,-3,2,-15,7,-6,-4,-10,6,5,9,-1,13,-14,-4,-10,1,-28,-3,-16,-8,5,-5,-4,-9,5,1,-8,-2,0,-15,16,-26,19,-8,11,-11,9,-14,18,-1,6,-11,22,-13,18,-10,6,-11,30,-18,10,-2,10,-13,15,-10,4,-20,21,-5,9,2,6,9,0,8,-6,7,-1],[2336,134,9,5,1,-5,8,-7,-2,-8,-2,-1,10,3,2,-4,-3,-1,0,-2,8,2,5,-4,13,-5,-2,-5,-18,-2,-1,-3,7,-7,0,-2,-11,-3,-6,2,-4,-4,6,-9,-15,-2,6,-3,0,-5,5,-3,-1,-2,10,-13,-5,-5,24,-21,-9,-4,-7,1,-6,5,1,-4,-4,-3,-5,-10,1,-20,-13,-9,-3,3,0,-6,-9,-9,2,0,-2,-7,5,-1,0,-4,-5,-3,1,-7,-4,-2,2,-3,-6,-9,-25,-11,-3,15,-4,-1,0,4,-2,-2,-3,1,-8,-3,-2,5,-5,-1,-6,6,-2,-5,-4,-2,-9,0,-9,-5,-1,10,-2,3,-15,-3,-2,1,1,2,-4,-2,-3,2,-6,-1,-3,19,-3,3,1,11,-6,7,-8,2,1,4,-4,4,2,10,-6,6,-1,9,1,7,4,2,-3,0,2,5,6,8,5,3,4,-6,10,-1,17,-6,-3,5,4,10,-1,5,5,0,1,7,30,8,18,22,2,6,9,2,11,7,1,-2,8,1,3,5,-4,4,4,4,6,0,17,28,1,-6],[1355,1525,-128,-19,-21,-6,4,-2,-15,-3,-2,-3,-8,2,-4,-4,-10,0,1,-5,-17,-5,2,-3,-2,-2,-9,2,5,-4,-18,-7,-33,3,-14,-2,-3,3,1,1,-9,4,18,4,14,9,16,2,-11,3,18,6,-10,1,-4,2,2,1,13,-1,7,3,-1,2,15,0,9,6,45,9,13,-1,5,5,35,-1,30,3,64,12,17,-1,9,-5,-1,-3,-23,-6],[1106,1466,23,-2,-5,-3,-2,-5,-8,-1,-6,-4,-1,-3,3,-4,-4,-5,23,-17,23,-7,-9,-3,-15,3,-3,-1,6,-2,-2,-1,-55,5,-6,1,4,1,0,3,11,1,-15,5,-2,1,2,3,-32,-1,-7,6,3,5,13,2,7,3,6,7,-7,2,16,3,-2,1,0,5,31,4,10,-2],[2855,1088,5,-5,-2,-7,9,-17,-3,-20,5,-10,7,-23,11,-22,7,-7,0,-4,-13,12,-19,-1,-11,-23,0,-6,13,-19,6,-1,2,-8,-3,-6,-3,10,-14,3,-10,-16,-5,11,4,14,-2,9,5,8,-7,15,6,16,-2,22,3,11,-10,11,2,1,-3,3,0,6,4,11,0,11,6,3,8,-1,3,9,-7,8,8,2],[2876,882,18,-3,13,8,-4,-10,0,-4,4,-7,10,2,-19,-8,-19,-2,-10,-10,-4,-8,-28,12,-9,-1,-8,-4,-6,4,-4,0,-3,-5,16,-10,-10,0,-5,-6,-7,-1,1,9,-5,8,0,6,12,7,-1,7,15,-2,5,2,0,7,7,17,1,4,-4,9,1,5,6,2,19,-17,18,-11],[2825,827,4,1,0,-14,7,-8,4,-10,0,-7,-2,-7,-7,-7,-2,-7,-7,-1,-3,-4,1,-21,-9,-17,6,-11,-8,-4,-2,-6,-9,-6,-2,1,1,7,5,6,-5,1,-4,-5,1,-5,-5,3,-4,0,-7,-13,-3,1,3,6,-4,2,-10,-10,-23,0,4,3,-6,2,-1,-3,0,7,-2,0,-5,-7,7,-5,-1,-3,-10,-2,-9,-13,-4,-1,-5,1,-6,9,-1,6,6,6,-13,3,-10,-1,-22,-8,-17,0,-3,-9,-8,4,-17,-1,0,5,2,3,7,0,31,22,22,0,24,5,3,-4,11,1,4,3,-1,7,13,13,3,13,9,2,-8,-8,2,-5,5,-2,21,9,12,13,10,6,8,15,5,14,-1,5,-5,1,5,7,-1,8,7,4,2,8,5,-1,2,-7,4,2,3,-1,3,6,-9,-1,0,2,3,5,6,-3],[2687,685,6,0,2,-9,-7,-4,-4,-7,-5,4,-6,1,-7,-3,-10,-12,-3,0,1,3,-4,0,-2,11,-7,-2,12,7,6,8,5,-3,8,1,0,5,7,2,8,-2],[2624,672,10,0,-3,-7,7,0,-1,-3,3,-4,-7,-9,-6,-21,-6,1,1,-4,-8,-5,2,14,-5,-3,1,-7,-9,4,3,1,0,3,-2,3,0,7,9,10,-3,1,1,4,-6,7,-2,-2,1,-5,3,0,0,-3,-6,1,-6,-4,2,4,-3,6,6,-4,-8,8,22,14,5,-2,5,-5],[2420,452,-3,-14,-2,1,-13,23,1,11,18,28,11,5,7,-7,-11,-36,-8,-11],[2218,400,2,-7,-7,-7,-4,-11,-9,-7,-10,-4,-16,7,-1,15,13,9,-2,0,1,3,19,3,8,-1,1,3,5,-3],[1600,196,5,0,9,-9,13,-18,10,-23,0,-8,-4,-9,-18,-9,-10,0,-3,3,-5,14,-3,27,1,2,1,-5,6,31,7,-2,-8,3,-1,3],[991,-249,8,-12,6,-34,4,-8,-1,-10,-4,-6,-6,10,-5,-1,4,-20,-2,-6,-6,-9,1,-13,-3,-9,-43,-129,-9,-7,-12,-2,-13,-6,-8,0,-21,11,-8,14,1,18,-9,20,5,21,6,3,12,26,1,9,-8,23,-1,18,8,14,2,10,8,1,6,4,8,-1,2,4,9,1,5,-4,-1,5,2,4,10,6,3,-5,0,6,5,8,2,1,1,-6,5,7,4,0,-4,6,5,8,-2,3,1,3,2,1,4,-2,11,9,2,8,-2,8,8,7,7,-7],[1004,897,-4,2,0,2,2,1,-1,-3,3,-2],[-3181,-1596,-25,-1,-31,3,-37,5,-12,4,4,5,17,6,17,-1,54,-13,13,-6,0,-2],[-1407,-1594,-27,3,-2,2,7,6,79,16,15,-1,-50,-16,-9,-5,-1,-3,-12,-2],[-904,-1576,33,-2,12,-14,-2,-6,-14,-2,6,-2,-2,-2,-113,-9,-11,-3,-88,-1,-4,2,0,4,19,9,22,-1,39,13,-1,3,-7,1,5,7,5,2,-3,1,26,15,45,5,45,-5,16,-5,-1,-5,-27,-3,-3,-2,3,0],[-1195,-1607,-2,-8,-15,-4,-41,2,-10,5,-22,-3,-50,9,7,2,8,-4,87,1,9,2,-8,1,-2,4,22,5,18,-2,-2,-5,10,-2,-9,-3],[-1401,-1384,-1,-2,8,0,6,-6,22,-26,1,-18,-6,-7,-13,-8,-27,-2,-45,1,-6,4,7,2,38,-1,13,2,-29,0,-5,3,17,1,5,3,-20,2,-9,3,-14,-5,-17,1,5,-3,-9,-3,-16,2,-12,4,1,4,5,2,14,-2,-1,4,3,1,16,-4,2,1,-4,3,3,2,25,-1,-16,3,6,3,20,-2,10,3,16,1,11,-4,0,5,-21,2,-6,3,17,6,15,-1,-15,5,-15,-1,-13,3,-3,3,3,10,-8,4,6,5,29,3,6,-3,1,-5],[-1383,-1053,7,1,3,-1,8,-9,-4,1,-1,-4,7,-1,3,-5,14,-10,21,-10,21,-3,-5,-4,-21,-3,-34,5,-18,-2,-12,4,-16,-2,-28,4,2,3,5,-1,15,3,2,-3,8,-1,-11,9,0,4,4,2,-1,1,3,2,3,-7,-5,0,8,-7,10,1,8,-3,1,-2,5,2,-19,7,-3,4,1,4,15,4,-1,3,-16,-1,-5,4,1,3,5,2,-5,4,9,-1,9,6,7,-3],[-1637,463,24,-1,6,-3,11,-1,11,-10,11,-1,21,-11,3,1,7,-4,-4,-1,2,-2,3,2,5,-5,23,-5,2,-2,-2,-6,16,-1,15,-7,0,-3,-19,-5,-1,2,-3,-2,-17,2,-31,-3,12,11,-3,5,-17,2,-8,6,-5,11,-12,0,-18,5,-5,5,-11,-1,-3,4,-2,-3,-11,2,-5,4,8,2,-3,3,-18,1,-13,-10,-10,-1,-3,-4,-9,-3,0,3,-7,-2,10,4,0,7,6,5,16,6,28,4],[418,1605,13,0,15,-4,3,3,0,4,11,1,6,-1,-4,-4,26,3,49,-4,6,-2,1,-3,-24,-6,-7,-4,-34,-4,-21,1,-4,2,3,1,-40,0,-19,3,-3,1,21,3,-37,0,-12,2,-2,2,12,2,-19,2,29,-1,4,1,-7,4,11,-2,1,2,-4,2,26,-4],[336,1598,21,-2,2,-2,-5,-3,-1,-3,15,4,8,-3,-2,-4,24,-4,14,1,3,-1,-5,-1,18,-5,-34,-3,-11,-4,-4,-4,1,-2,-11,-1,-4,-11,-8,0,-14,-9,2,-2,-5,-3,1,-3,-7,-1,-47,13,-7,5,14,1,4,3,43,2,-3,2,-56,-3,-6,2,-2,4,12,-1,30,7,24,0,3,1,-14,2,7,3,-28,-4,-3,3,3,3,-8,-2,-6,1,-5,-1,0,-3,4,-2,-11,-3,-19,0,-36,14,21,0,-8,2,-2,2,4,2,-2,1,-16,-3,-9,7,1,3,-2,2,20,1,12,-2,0,2,28,1,4,-1,-2,-2,-25,-3,16,1,12,-5,2,1,0,4,11,4,9,-3,14,-10,12,-3,-10,14,8,7,11,-3],[193,818,3,-8,-3,-5,1,-5,-3,-17,-10,2,-2,-6,-6,0,-5,5,3,13,-3,1,1,8,-5,7,0,4,10,1,11,7,7,-5,1,-2],[190,856,1,-13,-7,-15,-8,4,2,2,-6,5,2,3,-3,5,5,5,10,2,1,6,3,-4],[312,764,-10,-15,4,-8,-4,-7,-12,2,-7,6,-30,10,-4,4,6,8,3,-3,9,3,9,-4,34,6,2,-2],[-1055,1399,14,-3,3,-4,-34,-7,-12,3,11,1,-4,2,-21,3,2,5,10,0,-11,4,10,3,21,-2,11,-5],[-2544,1013,34,-7,13,-15,20,-9,7,-10,2,1,2,-5,-5,-2,-26,7,-6,3,6,5,1,3,-3,-4,-11,-1,-7,3,4,2,-6,1,0,3,-12,0,0,4,8,1,-8,1,-7,5,-4,-1,-3,5,-2,-2,-2,2,-8,0,-1,6,8,-1,1,4,-12,-2,-6,4,1,2,8,1,14,-4],[-1439,394,8,4,12,0,15,-5,5,0,4,-7,10,-1,-7,-3,18,-4,7,-7,-7,-7,-5,4,-6,1,-10,0,-15,-5,-3,3,-8,-2,-8,-12,-12,12,-17,-2,-12,2,-8,-4,-11,7,1,4,32,-3,9,3,-9,9,2,8,-14,4,0,3,10,3,19,-5],[-993,-5,11,2,14,-3,-9,-22,-4,-2,-2,2,-2,-4,-5,2,-2,-4,-4,-2,-5,2,-9,-2,-5,11,3,3,-4,4,3,13,8,3,12,-3],[-62,1170,-2,-4,-16,-7,-1,-2,4,-1,-6,-4,15,2,26,0,6,-5,-16,-18,-14,-4,8,1,5,-3,-14,-4,-9,1,15,-3,9,2,9,-3,10,-7,8,-17,23,-12,-2,-2,6,-8,-15,2,7,0,11,-7,2,-4,-6,-5,5,-2,5,3,10,0,12,-4,2,-6,-3,-7,-7,-3,-1,-3,-9,-1,3,-1,0,-3,-10,-2,20,-2,0,-3,-9,-5,-15,-4,-32,3,1,-2,-3,-1,-11,-1,0,-2,-19,2,-8,-1,-6,-8,-10,3,-11,-2,-7,-5,-10,0,-1,2,15,8,14,13,21,0,14,11,-17,-7,-12,4,-7,-1,3,2,-6,2,-10,-2,-5,2,-2,3,1,1,20,7,4,5,-2,7,-12,-2,9,7,16,4,7,-2,-1,3,2,1,6,-3,-6,4,2,5,-2,3,4,5,-6,0,-8,6,2,6,8,4,-10,0,-8,-3,-17,1,-2,-3,-3,1,-2,5,2,0,7,10,-4,4,1,3,5,2,-5,2,1,2,-9,-5,3,6,-6,-4,-3,-12,-4,-1,1,5,4,4,-2,0,0,5,8,14,-9,-4,-10,3,8,3,-2,1,6,7,-5,4,4,2,-3,2,3,5,9,0,-5,3,1,4,7,0,0,6,11,-1,24,3,4,0,-1,-3],[-144,1101,5,3,16,0,9,-8,-4,-3,6,0,3,-3,-4,1,1,-6,-15,-5,6,-21,-3,-8,-5,-4,3,-2,-12,-2,-1,2,-22,-8,-7,1,0,-4,-18,-4,-11,0,7,4,-12,-2,10,5,-15,-1,9,6,-9,2,12,1,-3,3,5,3,17,3,-4,1,-3,-2,-15,-2,8,5,4,6,7,2,-23,4,0,3,8,1,-4,3,6,1,-6,1,1,5,-5,1,1,2,30,0,-1,2,9,6,-12,1,7,4,3,5,12,2,2,-3,-2,-3,3,2,0,4,4,2,7,-2,-5,-4],[-3600,1380,23,-5,6,-3,-4,1,1,-2,12,-2,1,-4,5,2,-9,4,14,-5,-1,-2,45,-10,2,-5,-2,-2,7,2,3,-2,-2,-5,4,-6,-3,-4,8,-1,2,-4,6,2,1,-4,5,4,-9,4,5,3,-2,3,-9,3,17,1,11,-2,-4,-3,2,-1,1,3,14,-1,-10,2,24,-2,26,-12,-2,-2,6,1,1,-3,9,0,-1,-3,-14,-3,-2,-5,-15,4,6,-6,-16,0,-18,4,11,-5,-1,-3,-7,-1,7,-1,2,-3,-17,-4,5,-1,-2,-3,10,-4,-7,-1,-3,3,0,-4,-5,-1,-5,1,1,4,-8,-4,-16,7,-18,2,-8,4,0,5,-5,4,-19,3,-27,-2,-2,5,-9,6,4,-1,4,8,-6,-4,-5,1,-1,2,-4,-1,0,-3,-7,1,-2,-6,9,-5,0,-3,-13,-9,7197,0,-8,-5,-19,-4,-15,2,-17,8,-11,-1,14,-1,3,-3,-3,-1,-20,3,-30,-5,30,4,6,-4,-4,-2,25,3,1,-6,5,-3,7,-2,4,3,9,-10,1,-4,-6,-2,4,0,2,-3,1,3,2,-4,9,-3,1,-2,-3,-2,6,-5,-9,-9,-36,6,1,4,-7,0,-1,-3,4,-2,-53,-15,-18,-2,-9,-6,-6,1,1,-3,-10,-3,0,-2,-36,-12,-5,-10,-7,2,-8,8,-7,3,-16,0,-24,-4,-20,-11,-2,3,4,10,-25,-8,-3,-5,-10,4,-7,-3,1,2,-7,1,-6,-3,-4,-4,-1,-8,-22,-17,-4,-7,9,-8,5,5,12,-3,-10,-11,1,-9,9,-2,2,-9,-6,-4,-4,0,-4,4,8,5,-8,0,-3,-2,1,-3,-9,-3,-8,-12,8,-15,-9,-5,-18,1,-14,-7,-4,-8,3,-13,-8,2,-17,-7,-6,3,3,-4,-2,-9,-8,-12,-27,-17,-5,9,-3,22,-5,7,-11,47,3,17,6,13,17,12,3,3,-4,6,1,1,12,0,4,4,12,0,19,10,13,13,38,20,6,6,33,9,-3,3,9,6,-4,2,4,5,4,12,8,3,16,0,-20,5,-21,-3,-7,-13,0,-2,5,-2,-3,-3,-5,3,-9,-1,-33,-18,-12,-2,5,7,-12,-1,3,4,-1,3,7,7,1,5,-15,-4,-7,5,-42,-5,-8,-4,-1,-5,-19,-11,-15,-6,-13,-11,-3,-6,16,-2,4,-2,0,-3,-14,0,-9,-2,-13,2,-11,-5,-10,2,-4,-3,-15,0,-5,4,18,1,5,1,-2,2,-16,5,-17,-1,3,1,-20,4,-12,-2,3,-3,-8,1,-1,-4,4,0,-4,-2,-10,3,-15,-3,-19,4,-10,-6,-10,5,-34,0,-25,-3,-36,-19,-7,-10,-36,-17,-19,-16,-49,-24,0,-4,12,-3,19,0,-2,-16,9,0,2,5,-2,3,10,2,-6,-4,10,-3,-12,-8,14,1,12,7,0,-3,-6,-6,4,1,5,6,0,9,12,-2,10,1,18,-13,14,-6,0,-2,-4,-4,-7,2,8,-5,-2,-8,7,-5,-3,-6,-8,-6,-9,-16,0,-5,2,-9,-3,-4,1,-6,-4,-10,2,-3,-6,-11,-15,-10,-15,-17,-5,-10,-13,-15,-37,-29,-7,-10,-7,-6,-23,-12,-17,-5,-17,4,0,8,-7,-4,1,4,-4,-1,-13,-12,-9,0,3,-3,-2,-3,-10,-3,-10,-10,-1,-17,-24,-14,-19,-7,-3,-12,8,-2,11,-8,21,-33,0,-20,3,0,0,-2,-7,-15,-14,-2,-1,-5,-8,3,-7,-1,0,-5,-6,2,2,-3,-4,-4,-3,2,2,4,-7,-6,-3,1,-4,-4,-6,7,6,1,1,2,-4,0,-2,7,6,8,-2,2,5,4,-4,6,-1,11,-7,1,7,5,7,-4,3,3,-5,5,-2,12,-6,2,-5,-3,-7,5,-8,-6,-1,3,-6,2,4,3,-10,1,7,8,10,3,-8,2,5,10,-1,5,-11,4,-3,-3,-6,8,-5,-3,-9,1,-16,-6,-17,-11,-6,-1,-1,-3,-10,-2,-1,3,12,4,-1,2,3,4,-10,0,-1,3,5,2,0,4,6,2,9,11,-8,9,-2,-2,-11,1,-14,-13,-22,-10,-8,-11,-14,-3,-5,4,-5,-2,-5,-9,2,-6,7,-4,19,-3,3,-7,-3,-7,3,-3,13,-1,10,11,10,3,18,-8,8,2,12,-3,-4,-7,1,-2,-3,-2,-8,2,-18,-7,-5,1,2,-4,-4,-1,-1,-5,-5,-2,-1,4,-3,-1,-2,-2,4,-2,-17,-14,-6,-9,22,-12,12,-25,0,-7,10,-4,1,-5,9,-8,0,-2,-3,0,-24,8,-9,-3,13,1,2,-4,17,-10,5,-8,-10,-2,-12,-9,-7,1,-5,-3,6,1,3,-3,12,3,9,-6,8,-3,-12,-7,8,3,1,-3,-1,-7,-4,2,-5,-2,5,-4,-3,0,2,-2,-4,-4,3,-7,-7,-2,-2,3,-4,-6,-4,-1,2,-2,-5,-6,0,-4,-6,-6,-4,-9,-4,-1,-1,5,-3,-2,-2,1,6,-9,-9,-6,-6,1,4,-3,5,1,-1,-8,1,-4,-8,1,2,-4,-6,-1,-2,-5,-5,-2,0,-5,-11,1,-2,-3,-3,-1,4,-4,-8,-8,-4,0,-2,-5,-1,2,-4,-2,-4,1,-1,-4,-4,-2,1,-1,-5,-7,-16,-2,-3,-3,-6,2,-7,-4,-4,3,-2,-4,-6,0,0,-5,-7,2,2,2,-8,7,0,6,-2,-1,-3,-4,4,-6,0,-8,-8,-2,-1,2,-3,-6,-3,1,-4,-3,-5,4,-1,-5,-7,2,-7,-6,-12,-1,-9,-6,-3,3,-5,-8,4,-2,-1,-4,4,-3,-3,-4,-8,0,0,3,-6,9,6,12,-9,4,1,-3,-9,-2,0,3,-7,1,-3,5,-2,0,0,-5,-4,1,-1,-3,-9,-1,-8,-4,-1,-5,-4,-2,-9,1,1,-5,-4,-4,-1,-5,-10,-7,-8,-20,6,-9,12,-11,0,-5,-3,1,30,-29,4,1,15,-19,10,-31,-1,-11,4,-14,-2,3,-3,-2,1,-14,-5,-12,-35,-19,-5,5,-1,-5,-4,3,-3,-2,3,0,0,-3,-6,0,7,-4,-4,-5,-9,7,8,-11,-3,-2,-11,9,6,-8,0,-4,-13,-6,-8,-9,-7,-1,3,3,-1,17,1,4,4,2,-1,3,-8,2,-8,8,-8,2,-5,-2,-1,2,3,5,-3,5,-4,-5,-4,0,-1,11,-10,15,-1,-2,-17,12,-16,-1,1,16,-7,2,-12,-4,0,-24,-17,-37,2,-21,12,1,3,-14,6,-7,5,-20,-5,6,0,3,-3,1,0,-3,5,-8,12,-7,10,0,34,-32,5,-12,-2,-18,2,-16,10,-14,7,-15,-2,-3,-4,5,0,-3,-10,-2,-3,4,-12,6,-29,21,0,7,-12,14,2,1,-4,7,-5,33,-5,9,-8,9,-2,9,-5,0,-13,18,-2,2,-4,-3,-2,1,-1,10,9,29,-3,-3,-1,1,-1,12,5,6,1,12,3,2,-5,1,1,10,-2,0,2,2,-3,16,-6,16,-3,-5,0,9,-4,10,2,0,-4,4,-2,21,-2,2,2,11,-6,-1,-4,12,-7,6,1,-7,-3,-7,-6,-4,-5,5,2,-6,-11,-6,-7,-9,-2,1,1,7,-3,-5,-5,-1,-1,8,-5,-6,1,12,-5,-8,-4,-2,7,31,-7,24,-4,3,0,8,-2,-8,-9,9,7,-2,3,4,-8,7,2,2,-9,3,-2,-4,-3,4,1,7,-4,-4,1,3,-3,4,-1,-5,-8,10,-5,7,-4,24,-1,-1,-6,12,-6,-5,-5,-1,-6,10,-1,10,-1,-4,-6,1,7,-4,-3,-10,3,-8,-7,-10,-4,1,3,5,-5,-3,-1,2,2,7,-4,-9,-5,-5,-1,11,0,-8,-3,-4,-4,2,-2,6,-2,-3,2,-6,-4,2,-2,-3,-2,10,-1,-9,-3,-1,-3,3,-1,-3,-3,1,2,10,-5,4,4,-5,-4,-5,-17,-7,-5,-5,3,-11,-5,-8,-7,-6,-3,1,-1,-3,-13,-4,-1,4,-5,-3,-1,-3,5,1,-14,-10,-13,-17,-35,-24,-2,-11,-10,-4,-9,0,-6,-12,-7,3,-7,-4,-5,-13,5,-31,-3,4,-2,-2,6,-5,-2,-13,-8,-14,-3,-14,3,-1,0,-19,-11,-1,-7,-14,1,-4,8,-3,-8,1,-12,-3,-4,-4,-3,-10,-11,-6,-9,4,-10,12,-4,11,-2,10,4,-8,-2,7,-13,29,-15,24,-11,39,-9,11,-3,7,3,0,-4,3,2,2,-3,1,-7,15,-10,44,3,7,-1,3,-2,-3,-1,2,0,4,4,0,-4,1,-3,10,5,16,-2,9,-3,5,2,2,-3,0,10,6,-11,-1,3,5,-4,1,1,3,5,2,-12,0,2,-3,-5,-6,3,-1,1,-4,-5,-8,-20,-8,-10,2,-31,29,2,3,5,-3,18,5,6,11,-3,-3,-14,-4,-17,6,-8,10,8,6,-11,-5,-2,5,-1,-2,-5,3,-6,0,-5,5,-3,12,-9,2,0,8,-5,7,-6,-2,6,-1,-33,-3,-3,-2,-12,4,-10,-1,-1,-3,-17,1,-7,-2,-2,1,-16,-2,-15,4,-3,3,-2,-3,-19,4,-8,-2,-5,3,-20,2,-9,3,-6,20,-6,7,-13,0,-29,-13,-8,4,-11,1,-20,11,-4,6,-18,5,-6,6,-5,12,-4,4,1,2,-4,2,-1,5,-10,10,-2,6,-10,-3,-10,6,4,2,-5,1,-3,-9,-8,-2,-9,1,3,-9,-4,1,-5,-4,7,-1,15,-29,0,-4,9,-4,3,-6,15,-11,-3,1,4,-8,-1,-4,-2,0,14,-25,1,-1,1,2,-2,10,5,12,5,3,6,-5,-1,-7,2,-10,-3,-8,-4,-1,3,-1,-2,-4,6,0,3,-2,2,-5,5,-1,11,4,23,-2,7,2,5,3,7,10,24,20,4,8,5,3,-2,-14,1,-13,6,-11,11,-11,31,-8,14,-17,7,-3,0,-4,-9,-16,-9,-8,-9,-14,-5,0,-1,4,-6,-7,-3,-11,2,-14,-20,-5,-8,-15,-18,-3,-5,-5,1,-6,-5,-5,-20,-1,-29,-11,-7,-6,-1,-10,-18,-8,-39,-12,-14,-12,-13,0,-12,-8,-12,-4,-23,-2,-12,-11,-22,-4,-9,2,-5,11,1,9,-4,6,-3,19,-6,6,3,2,0,22,-10,20,-13,11,-18,35,-13,10,-7,3,-10,11,-5,19,1,14,-12,22,-11,10,-7,2,-7,10,1,3,-2,7,-39,55,-12,0,7,30,-4,-6,-7,-25,-4,-5,-19,16,-14,28,-2,0,-2,-6,5,-7,1,-7,18,-21,0,-6,6,-8,2,-11,25,-44,12,-10,-5,-1,-1,-2,4,-17,23,-17,2,-10,6,-10,-2,-2,1,-18,5,-26,22,-15,7,-12,12,-38,6,-9,1,7,7,-9,20,-8,9,-12,12,-8,3,-8,2,0,6,-7,6,-1,5,-9,0,-6,-16,-11,12,1,23,-22,13,0,17,8,15,-2,17,8,33,2,21,6,14,9,9,-3,-3,-10,1,-14,-2,-4,3,2,4,-3,-9,-1,-3,-18,-19,-30,-16,-36,-21,-33,-39,-41,-23,-13,-24,-19,-34,-36,-12,-18,-10,-3,-2,-8,-12,-6,-2,-11,-12,-25,-5,-3,-9,-28,1,-6,14,-13,-5,-10,0,-6,3,0,0,-4,-3,-9,7,-15,1,-16,14,-7,4,-6,-2,-2,2,-2,-4,-10,4,-26,-3,-6,2,-1,1,-22,2,-2,-1,-7,3,2,1,-7,-5,-6,-1,-7,-11,-16,-4,-1,1,-3,-15,-10,-19,-6,-13,-6,-11,-9,-11,-15,-3,1,0,-3,-8,-3,-18,-16,-6,2,2,-2,-1,-13,6,-7,5,-17,1,-15,2,-1,1,7,2,-4,0,-13,-3,-15,0,-3,3,1,-2,-7,-9,-10,-33,-12,-11,-8,-4,-7,5,-5,2,3,-1,-15,-10,-33,-21,-18,-28,-38,-42,-35,-25,-13,-16,-1,-5,-6,-11,2,-3,-4,-5,0,-18,3,-9,-2,-14,2,-15,-7,-25,-2,-11,-7,-14,4,1,2,-5,3,-5,0,-2,5,-5,0,-1,-5,-2,3,2,10,-12,17,2,3,3,-1,5,5,-3,15,-17,26,-12,29,-21,21,-7,11,-4,18,-4,4,-2,25,-7,17,-1,35,-20,31,-20,39,-13,19,-1,43,5,7,11,41,9,13,8,6,6,8,3,21,-17,40,7,7,1,7,-11,28,-11,17,15,5,-12,-3,-4,4,-1,9,-8,16,-41,41,6,-1,-9,4,-6,9,4,0,-5,1,-4,11,5,-7,4,2,-4,1,1,3,-6,1,-7,14,5,-2,7,7,1,14,2,-4,7,-2,4,3,-9,2,-4,5,3,2,2,-1,0,9,-4,2,8,16,3,23,-6,9,2,1,-2,0,-2,4,4,1,-1,4,-4,0,-1,-3,-9,4,-2,9,-5,2,1,-2,-3,0,0,4,-6,3,1,-7,-13,-1,-2,3,-5,-2,-4,3,1,-4,-5,-2,-3,6,2,-7,-4,0,-1,3,-1,-3,-6,-1,0,3,-3,-3,-12,11,-3,10,4,2,-3,-1,-4,3,5,1,-2,2,-5,-1,-5,8,-8,6,-20,2,5,3,-7,-4,-41,-5,-7,-7,-14,-1,-45,-20,-25,7,5,1,-3,1,0,3,-4,-4,-20,3,-5,-1,11,0,-17,-2,-8,1,-1,-1,6,0,-17,-3,-33,-13,-32,14,-23,21,-10,4,-19,16,-15,6,0,7,-7,1,-2,7,-6,6,3,0,4,4,-6,-1,0,5,3,1,-4,2,-4,8,-5,3,0,8,-2,-1,-5,5,-8,2,-3,6,0,4,-2,-1,-4,5,-2,-3,-1,7,-3,-2,0,2,-4,1,-1,6,8,2,-4,2,-3,-2,-2,4,8,3,-17,-3,1,3,-9,2,2,4,-4,-1,-7,5,7,3,-3,2,-3,-1,0,16,7,-4,19,4,-20,-2,-6,11,3,3,-4,-1,-7,13,-8,2,8,3,12,17,2,17,8,26,-3,22,-6,7,4,3,-3,-1,5,16,-5,8,-3,0,-6,9,-4,-5,3,21,12,14,3,10,8,14,-4,-3,2,4,20,17,2,14,8,17,16,10,13,23,28,8,27,22,11,14,0,7,-5,5,2,14,9,14,2,9,15,14,32,14,11,17,9,20,12,2,1,-6,12,-8,25,0,9,4,2,-5,19,-1,20,11,9,4,8,0,7,6,19,7,27,2,7,4,17,2,19,0,11,-5,24,9,9,-4,6,1,-1,3,5,-1,9,-4,18,3,18,7,3,-1,0,-3,1,2,6,-1,2,-8,2,-1,11,6,2,0,2,-4,-13,-12,2,-7,8,-5,2,-8,-8,-11,-13,-10,0,-3,5,-6,8,-1,0,-4,5,3,6,-7,-1,-1,22,-8,9,-1,11,2,38,-10,10,-19,43,-10,22,-13,13,2,8,8,3,6,-4,14,3,8,10,8,22,7,10,-1,18,-6,0,-5,4,-3,17,-4,15,0,7,-9,13,1,17,-3,46,-12,23,8,4,4,10,2,-7,-3,9,1,2,3,8,-3,8,2,5,-4,-5,3,-3,-4,7,-4,4,2,-1,2,7,-5,21,2,11,3,6,6,23,53,7,6,-1,13,-4,7,4,9,-3,6,8,7,0,3,-3,2,-13,-7,-14,5,-20,-12,-18,-3,-8,3,-8,7,-15,5,-12,1,-4,-12,-15,-2,-10,3,-5,8,-13,2,-4,-3,-2,0,2,2,-11,-1,-2,1,11,2,5,4,-20,-1,1,3,5,0,-10,10,4,2,0,5,-19,6,2,1,1,6,4,-6,10,2,-5,1,-3,4,5,4,-4,1,1,3,-3,4,4,5,-16,-2,2,11,11,8,11,1,9,-2,2,1,-2,2,2,0,3,0,-1,-3,21,1,-4,3,3,2,18,2,-15,4,1,5,42,-2,21,13,20,5,29,-1,5,2,3,0,-1,-3,4,-3,15,-1,7,-9,8,2,5,-3,27,-5,21,3,16,-3,23,9,6,6,1,5,-7,16,-31,14,-23,17,-10,2,-7,6,-7,0,-6,5,-11,4,6,3,-5,1,3,2,7,-4,9,3,-1,3,7,9,3,-1,2,3,6,0,-12,6,-3,5,15,0,-1,3,16,5,-1,4,-33,-4,-15,-7,-19,-2,-16,-10,5,4,-1,3,-8,-5,3,-10,9,-8,14,3,8,-1,-3,-7,-19,1,-7,-6,-13,-2,-11,-6,-9,3,3,7,-1,4,-21,6,23,11,-1,3,-8,2,-14,-2,-13,4,3,3,-9,2,16,-1,5,2,-11,1,-6,11,3,-5,-1,-6,-6,0,0,3,-3,-3,-12,-2,-12,-14,-11,-3,2,-7,-4,-10,-10,-2,1,5,-3,-1,-3,-8,2,0,-5,-5,-2,-16,-2,-2,-6,0,-4,-4,-1,-9,-8,-6,10,-8,4,-10,17,-6,-2,-5,-16,2,-13,-3,-5,-5,-10,-4,-11,-9,1,5,11,7,-14,-1,-5,5,-15,3,-6,-3,-6,2,-8,-5,-7,1,2,-7,7,-1,3,-4,-9,4,-3,0,4,-5,0,-3,-6,5,-4,1,0,-4,5,-2,-6,1,-2,4,-8,4,0,4,-5,-2,-1,-9,15,-17,-4,-2,0,3,-5,1,0,-3,3,-2,-10,-4,28,-12,2,-10,-2,-1,-8,7,-10,-3,3,-6,6,-3,-7,-2,-8,4,8,-22,-9,7,-2,0,-2,-7,-8,12,-3,-1,-1,-5,-3,2,-3,5,2,6,-12,10,6,6,5,0,4,3,20,-8,7,4,-16,6,-19,-3,-2,4,-1,-3,-4,1,-7,9,7,1,0,3,-6,-1,-10,7,-9,14,-11,7,3,0,-2,5,5,23,-8,3,-11,10,-32,11,13,-3,-16,11,-18,2,-16,13,-2,2,7,0,-9,7,-3,10,-6,4,-5,1,-9,-10,-7,13,6,3,-3,2,-9,0,-19,-6,-1,-4,6,-6,-5,-5,3,-10,23,-13,9,-17,11,-9,12,-6,20,-1,-5,-8,41,-17,10,-9,-2,-8,-5,3,-5,7,-7,0,-6,4,-5,-1,-9,-14,12,-7,1,-8,-11,-4,-1,-8,-10,-9,-8,2,5,11,6,3,0,4,-10,21,-15,5,0,4,-4,4,-8,-1,2,3,-8,1,-6,9,-14,0,-28,21,-10,2,0,3,-9,8,-4,0,0,5,-6,15,-29,9,-15,-10,-15,-4,-14,-10,-9,-3,-14,4,-7,4,-7,-2,-13,5,-16,-8,-4,-7,5,-11,-3,-1,2,-6,-23,-13,-21,-5,-7,-5,4,-2,-6,-2,-19,-22,3,-9,8,-6,-14,-9,-6,-11,2,-2,-13,-2,-6,-3,-9,-12,-45,-2,-6,-4,-10,-2,-4,-5,-6,-2,-8,3,-7,9,4,5,-4,-1,-9,9,-20,-6,-15,2,-8,-1,4,8,-2,20,5,-1,-3,2,-8,-1,-1,4,5,2,4,7,-7,-7,-7,1,2,11,11,15,3,13,-1,19,-3,1,2,4,-2,0,0,3,4,3,-2,1,1,2,-1,5,-5,-1,2,4,-6,4,1,3,19,6,0,3,11,3,13,-4,24,2,27,-5,18,2,11,-3,4,2,17,-2,10,4,5,20,3,3,-1,1,-2,-2,3,18,11,-11,-5,9,-8,5,3,1,-2,11,-13,4,-6,7,2,4,-4,2,2,2,7,-1,-15,2,1,3,-6,1,-1,3,-30,3,-8,5,7,2,-5,3,7,0,-9,1,0,4,29,6,11,-6,5,2,9,-1,2,2,10,-1,-3,3,-1,8,-5,10,12,0,2,-6,20,-2,11,3,-5,1,1,4,24,8,4,3,0,10,3,4,34,9,15,0,-15,3,17,-2,-6,3,4,0,-5,4,2,3,9,7,5,13,6,0,10,6,25,4,8,-3,-3,2,3,5,9,1,7,0,4,-5,3,3,3,-4,2,10,12,-1,12,-6,-16,8,-2,6,-5,1,6,5,-5,5,-3,7,2,0,0,4,-10,5,0,20,10,-2,5,5,6,-1,1,6,-3,1,-7,-7,-10,1,7,7,17,1,10,9,13,3,-3,-3,1,-7,-4,-5,0,-8,13,-3,-4,-4,-8,0,-3,-8,-6,0,2,-2,-8,-5,1,-5,-4,-4,5,-1,1,-4,5,-3,-3,-4,18,-3,5,2,1,-2,-4,-6,11,-1,14,4,10,6,9,-1,8,-5,6,0,4,-7,13,-3,-1,3,-12,2,-2,5,11,-5,36,8,7,5,14,4,17,2,13,-3,-6,1,8,-8,11,1,9,5,2,5,15,4,8,10,-1,-5,-9,-7,12,-1,1,10,-4,7,0,17,14,18,16,3,15,-12,7,-3,15,6,-2,11,5,11,-9,-2,-7,2,-5,6,4,3,-4,0,-1,2,1,6,12,2,-1,1,7,2,21,1,1,3,48,-5,3,3,0,5,6,-2,3,3,9,0,4,3,20,-2,-9,6,-13,0,-8,4,-3,3,2,-1,1,2,-3,2,-39,-6,0,5,-3,-5,-9,1,2,-2,-6,-2,-2,2,-24,-7,-20,0,-9,-4,4,4,-6,4,-3,-3,-6,0,3,7,-23,4,-2,7,4,11,-1,1,2,1,-7,8,2,6,-5,6,7,9,4,0,-2,3,15,2,-1,3,6,4,21,8,19,15,15,1,-1,2,2,1,-2,3,2,7,-13,3,-1,4,-31,-2,-14,2,-3,-5,-14,-4,1,-3,-4,1,3,-3,-8,-7,7,-7,-10,-5,-5,-7,-43,-13,-6,-4,4,0,-1,-2,-6,-2,-5,1,0,-4,3,-1,-8,-3,-5,1,1,-3,4,-2,-5,-8,1,-3,-5,0,-1,-3,2,-17,8,-3,6,1,17,-10,3,-7,-20,-8,12,1,1,-1,-6,-5,-26,-9,-16,0,15,-3,-6,-1,2,-5,-4,-8,2,-6,-3,-5,1,-4,-11,-17,-3,-1,-21,0,-1,-2,-4,0,-7,-4,3,-6,-3,-3,-18,-1,-8,1,1,7,-10,11,7,-1,-3,4,4,0,1,3,-10,6,-10,16,-3,0,-1,5,-5,3,0,5,-4,0,-2,13,5,1,-11,3,-4,4,-1,7,-1,-3,-3,-2,1,-4,-5,-6,-7,-1,-6,3,2,-3,-30,-16,-14,-3,-9,0,-2,3,-3,-2,-4,1,2,3,-12,3,-9,4,0,8,10,-3,5,3,-5,-1,-4,3,1,4,9,5,-25,-8,2,8,4,3,6,-1,9,3,-9,1,8,8,7,3,1,-5,3,5,6,2,-17,-3,-20,-14,1,9,10,0,-8,2,-3,5,10,5,-11,-1,-2,8,36,2,5,-4,0,3,11,2,-5,2,2,3,-6,-6,-11,3,-4,-3,-26,1,-2,5,7,1,-8,4,0,4,21,-2,15,1,-30,2,-3,2,1,2,15,5,14,0,-9,0,4,4,23,-1,4,1,-3,1,11,2,-27,-1,4,5,12,3,11,0,10,-5,-9,6,10,4,-6,3,6,2,10,0,0,-3,11,4,6,-5,15,1,0,4,12,3,-3,2,5,2,-7,0,-4,-2,3,-1,-2,-2,-18,-5,-9,4,0,2,19,12,20,7,-5,0,4,5,25,4,3,3,-10,-3,-6,3,12,11,7,1,-5,3,25,4,-19,-1,-1,4,3,4,15,3,-6,2,9,4,26,2,-19,1,10,6,13,-4,2,3,-9,2,1,3,-9,-2,-1,3,7,3,9,0,-6,2,14,4,6,-7,-1,2,3,2,-4,4,27,3,-21,2,18,5,6,6,8,1,0,3,3,3,12,-3,-5,4,8,1,4,4,10,1,-1,-8,6,8,7,3,1,-7,-5,-5,8,4,5,-1,-4,4,1,4,11,0,6,2,11,-3,-4,4,-9,4,27,2,13,-7,1,5,13,5,7,4,-3,3,10,3,21,-4,-11,-5,-5,-7,1,-2,29,16,5,-1,-4,-4,2,0,-1,-5,8,2,6,6,5,0,-6,2,2,2,5,2,11,-1,5,-1,0,-3,-10,-3,7,-1,-1,-8,8,10,5,2,18,-4,6,1,3,-3,15,-3,0,-3,-14,-3,-29,1,16,-3,2,-5,8,-1,3,3,4,-3,5,2,15,-2,11,2,0,3,20,-5,-2,-2,-14,1,-2,0,6,-3,12,-1,0,-2,9,2,-2,-6,-4,-2,11,5,43,-2,38,-10,14,-7,22,-6,5,0,0,2,12,-6,11,-3,4,-9,4,-1,-3,-7,-22,-11,-29,-5,-63,7,-14,4,-6,-1,-1,2,-26,4,-6,3,2,2,-21,1,26,-9,0,-3,9,-2,-6,-2,15,-2,12,-6,2,-4,-8,-7,8,-8,3,-5,-2,-4,4,-2,12,-1,14,-8,22,-4,10,3,2,3,-2,4,-15,2,-12,8,-1,3,5,1,2,3,57,-11,6,3,8,1,-13,11,0,5,18,7,15,3,15,8,21,-2,8,-3,-2,-3,11,-2,0,5,8,8,-1,6,-3,3,-10,3,8,15,0,5,-17,8,51,-3,16,-11,0,-2,-23,-2,-13,-7,13,-4,7,-6,12,-2,23,4,5,12,19,2,-2,4,8,-1,34,10,23,4,8,-4,6,3,-7,2,29,8,14,0,-14,-2,3,-1,-4,-4,4,-4,-14,-4,32,-1,1,3,10,4,13,2,22,-2,20,7,18,2,6,-5,-5,-3,0,-3,13,-2,3,2,0,5,12,1,9,5,-16,12,15,5,66,-6,15,-4,-1,-2,42,-8,15,-7,15,-3,13,12,-12,0,-9,6,-2,5,-8,2,-11,2,-3,-3,-2,4,3,5,6,2,-2,2,3,11,-12,1,3,5,-4,1,5,4,27,8,23,25,42,-1,26,-4,-5,-14,-14,-11,15,-6,2,-4,0,-10,-5,-3,3,-10,0,-17,20,-9,-9,-6,-2,-9,-9,-3,-15,-12,-10,-1,4,-5,-17,-4,-6,2,6,3,-34,1,4,-4,16,-4,41,-3,5,2,2,4,28,9,6,8,13,7,0,6,-7,7,4,7,10,2,27,3,16,-11,-1,-13,11,-5,23,1,-26,3,-1,5,2,4,7,1,-7,13,-33,7,-24,-3,-20,2,2,4,-6,8,5,8,10,8,-15,12,-10,5,11,8,27,6,2,5,-6,8,11,0,5,-4,3,-6,-10,-7,0,-3,5,-3,-4,-4,9,-4,37,-2,14,-4,14,0,-10,2,-6,4,-35,6,-8,7,16,3,14,-4,13,1,-4,4,-11,1,21,5,18,0,27,-6,18,-8,29,0,3,-1,-5,-4,-14,-4,-1,-5,2,-4,-4,-4,1,-4,8,10,8,0,1,-6,-7,-8,8,-2,-1,4,9,1,5,4,-12,11,8,9,0,3,-7,3,-11,1,-11,7,-25,5,-4,4,4,5,-9,6,4,6,126,7,3,-2,-25,-7,0,-2,18,-5,-15,5,0,2,23,3,9,4,-7,2,-13,7,-11,1,8,3,17,-2,-29,6,8,3,9,-2,8,2,8,4,-10,1,1,2,13,0,51,9,77,6,-23,0,1,4,6,0,47,1,10,-1,-9,-4,17,2,2,0,-2,-2,43,7,22,-4,-4,-5,6,3,-1,4,-19,7,55,-1,-13,2,3,3,-4,2,2,4,32,10,28,5,41,-7,-37,-6,55,-1,10,-2,-16,-8,-5,1,0,-2,26,0,10,5,58,-1,17,-3,3,-1,-3,-2,13,0,4,-5,-3,-2,12,4,6,-7,6,0,-6,-7,-22,6,10,-6,6,1,10,-3,-3,-3,-14,-6,-61,-14,1,-1,-2,-2,-32,-9,-19,-2,-11,-5,-10,-1,-21,-10,11,1,16,6,25,0,60,11,2,1,-3,1,-20,-1,3,4,8,1,16,-1,2,2,8,0,-6,-2,3,-2,15,-3,13,1,3,2,-2,2,4,-1,7,-5,-5,-4,7,-2,-1,-6,-6,-6,10,-2,-9,3,7,5,0,4,7,2,-8,3,11,2,26,2,62,-2,10,-2,-10,-1,0,-4,26,-5,56,-2,4,0,-4,2,12,-1,9,5,-6,5,2,4,23,2,21,-6,13,2,1,-3,5,-1,10,4,14,-1,27,-8,-10,-4,8,-1,5,-3,-17,-3,18,-2,2,-3,-2,-4,-7,0,-24,6,23,-13,6,3,5,-3,-12,-2,6,-1,12,-10,16,-4,4,1,5,-4,9,2,12,8,4,8,8,6,10,-7,11,-3,20,-1,28,4,37,-9,-2,2,9,2,-8,1,7,4,11,1,8,-4,16,1,-6,4,0,4,-7,1,17,5,-20,-1,-1,4,9,3,30,2,-9,5,3,1,109,-9,0,-2,-29,1,-13,-3,3,-1,51,2,-15,-7,-2,0,5,4,-10,2,-2,-4,2,-2,-14,0,-1,-4,4,-1,17,2,24,11,45,-4,10,-5,-19,-2,-2,-2,33,-4,1,-1,-11,-4,17,3,13,-2,10,-6,-7,0,15,-3,68,5,56,-3,13,-3,11,-6,2,-4,-5,-9,2,-1,21,-4,3,-10,6,-4,-10,-7,5,0,9,7,0,10,12,4,21,2,74,-4,19,5,6,-3,3,-7,20,-3,6,-6,19,1,9,6,-8,9,-9,1,7,4,0,5,56,-6,3,3,49,-1,59,-10,20,-8,-7197,0],[1014,939,-16,-7,-11,-2,-2,-4,-11,-4,1,-4,-5,1,-17,-7,-4,2,1,-4,-8,-14,-2,2,-5,-5,-1,-4,12,-7,3,-11,4,7,-4,-17,6,-7,22,-21,12,-17,7,-4,8,-2,3,-4,-9,0,-7,-2,-4,-12,0,-5,-4,-6,-4,1,-2,-14,5,-15,21,-5,4,-5,12,-7,16,-4,40,7,3,0,-4,-2,5,-1,-3,23,1,20,-3,5,-7,3,-4,-2,2,7,7,-1,-3,2,1,5,-10,2,1,-5,-5,6,-1,7,4,13,4,-5,9,0,5,-3,11,1,-2,3,8,0,0,4,-12,9,-7,13,-16,-3,-3,-6,1,-10,-8,14,3,17,-14,2,-6,6,-6,0,0,7,-9,14,-12,4,3,4,23,-1,-11,7,8,9,36,0,-9,4,8,13,-2,6,2,3,-5,6,-8,1,-7,-3,-19,5,-10,-3],[-311,1325,19,3,-10,-6,8,-2,-3,-5,9,1,2,-2,-3,-3,6,2,11,-3,-4,-3,3,-2,-2,-1,4,-1,-1,-2,-5,-1,0,-3,-4,-2,-7,0,-1,-5,-10,-4,-18,-2,-16,-7,-23,-3,-3,-3,-14,-3,-31,3,-6,3,2,2,-5,-1,-10,4,-30,-2,-1,5,4,-2,9,1,12,7,-12,-2,3,2,-2,0,1,2,7,3,-11,-2,-4,2,2,2,-4,1,-27,-1,-4,2,42,4,2,3,-14,0,13,5,-21,3,-20,-4,-11,2,4,2,8,-1,-5,5,10,-2,6,1,-11,2,7,1,-6,2,7,0,-3,2,3,2,9,-4,7,1,1,-4,3,1,0,3,-10,3,9,1,-12,2,4,2,9,0,21,-8,-2,-2,4,-1,-2,-3,-5,-1,6,-2,-2,-3,6,-4,7,8,7,-2,2,10,3,1,14,-7,2,7,11,2,14,-9,-3,8,8,0,7,-4,8,5,13,0,-1,5,6,1,5,0,9,-5],[-1456,376,-6,0,-4,3,10,-3],[336,865,-8,1,4,2,5,-1,-1,-2],[-40,985,-5,-1,1,1,4,0],[-1295,356,3,-1,-6,-1,3,2],[-3503,-423,1,0,-1,-2,-4,3,4,-1],[1054,908,-3,1,2,1,1,-2],[-1169,-1040,0,-2,-2,1,2,1],[802,322,0,-2,-2,1,2,1],[2472,-34,-2,0,1,4,1,-4],[1331,1411,-3,1,1,3,2,-4],[3280,-1497,-5,3,9,2,-4,-5],[3297,-1351,-4,1,1,5,4,-3,-1,-3],[3353,-1563,-27,-3,-6,4,17,-2,13,4,3,-3],[3342,-1546,45,-4,-17,-4,-22,1,-13,-4,-11,7,9,2,-5,3,2,1,10,0,2,-2],[3397,-1472,-7,1,6,5,3,-4,-2,-2],[2020,-1314,-15,2,6,4,7,0,7,-3,-5,-3],[1716,-1339,-3,-1,-7,4,10,1,3,-3,-3,-1],[1852,-1316,-7,1,5,1,2,-2],[1398,-1438,-2,-3,-2,2,4,1],[1369,-1446,4,4,4,-1,-8,-3],[1932,-1321,8,-2,-12,-1,-2,0,2,2,4,1],[1440,-1413,-7,3,0,3,3,2,5,-5,-1,-3],[3252,-1330,-6,2,0,3,6,-5],[2005,-1324,-3,0,4,2,-1,-2],[1977,-1329,-5,1,7,0,-2,-1],[2068,-1309,-4,0,-2,3,-7,3,8,-1,5,-5],[-2905,-1514,-18,3,8,1,10,-4],[-2932,-1539,-10,-1,0,3,17,-1,2,-1,-9,0],[-2987,-1534,21,-1,-14,-2,-9,2,2,1],[-2621,-1492,-22,3,8,3,15,-2,-1,-4],[-2391,-1482,-7,0,5,2,-3,4,18,-2,-13,-4],[-2335,-1483,-13,1,20,5,5,-1,-12,-5],[-2547,-1492,-11,1,-5,4,18,-2,2,-1,-4,-2],[-3240,-1662,-21,0,-15,5,28,-1,15,-3,-7,-1],[-3005,-1536,-12,1,13,1,2,-1,-3,-1],[-2934,-1525,-14,4,9,-1,5,-3],[-2936,-1533,-2,-1,-9,2,4,1,7,-2],[-3209,-1632,-70,4,30,2,40,-6],[-3008,-1547,-22,2,10,1,12,-3],[-2985,-1542,-31,2,19,3,12,-5],[-3160,-1642,-20,6,23,-5,-3,-1],[-118,-1411,-5,-1,-6,3,10,1,1,-3],[61,-1412,-9,1,12,3,0,-2,-3,-2],[-59,-1424,-7,0,-2,3,9,-3],[26,-1405,-3,-3,-4,6,9,1,1,-2,-3,-2],[-51,-1415,9,-1,-14,-7,0,3,-4,3,-11,3,20,-1],[91,-1410,-7,1,-3,3,9,1,2,-2,-1,-3],[971,-1336,-5,1,7,1,3,-2,-5,0],[324,-1400,-13,3,7,2,13,1,-7,-6],[537,-1408,-10,-1,-7,2,-1,2,7,4,6,-1,5,-6],[-622,-1596,5,1,1,2,24,-5,-16,-2,-28,3,-4,2,6,2,12,-3],[-679,-1586,-53,0,21,4,32,-4],[-66,-1411,-4,1,7,4,9,-2,-1,-2,-11,-1],[-412,-1478,-1,-5,5,-3,-2,-4,-6,1,-7,6,-18,1,18,3,9,6,4,-1,-2,-4],[-322,-1454,-7,1,-1,2,4,1,4,-4],[-250,-1443,-9,2,3,1,6,-3],[-647,-1593,-5,0,4,2,9,0,-8,-2],[-914,-1210,10,-5,-15,3,0,1,5,1],[-1081,-1226,-3,1,4,2,-1,-3],[-1345,-1589,-26,0,17,5,13,-1,-4,-4],[-1103,-1224,-3,-1,-2,4,15,-1,-10,-2],[-1111,-1263,8,-1,1,-2,-1,-1,-14,1,-11,-3,-2,2,9,4,10,0],[-1117,-1271,-8,2,10,1,-2,-3],[-1145,-1291,-4,2,11,2,-7,-4],[-1160,-1238,7,-2,-16,-3,-2,-2,-9,1,6,4,14,2],[-1239,-1282,-1,1,4,2,-3,-3],[-1240,-1394,-11,10,6,0,9,-4,-4,-6],[-1266,-1297,-5,-1,7,3,-2,-2],[-1247,-1288,-9,-2,6,5,-2,3,3,2,8,-3,-6,-5],[-1121,-1262,-6,-1,-5,2,11,-1],[-1213,-1251,16,-1,-7,-3,-4,3,-13,-2,-2,2,7,3,3,-2],[-1223,-1400,-5,1,5,1,0,-2],[-1215,-1414,-3,0,-1,3,10,0,-6,-3],[-1211,-1421,-8,2,7,1,1,-3],[-1213,-1277,-6,0,3,0,2,4,3,-1,-2,-3],[-1823,-1464,-7,0,3,6,-6,6,17,0,-2,-4,2,-4,-7,-4],[-2091,-1463,-7,-1,-5,4,4,1,8,-4],[-1901,-1453,-3,1,13,3,2,-3,-12,-1],[-1434,-1405,7,-1,-7,-3,-2,3,2,1],[-1440,-1394,-16,1,-3,2,2,2,8,0,9,-5],[-1478,-1467,-5,1,6,4,6,0,-7,-5],[-1317,-1317,-6,0,0,2,4,4,6,0,-4,-6],[-1332,-1324,-5,-2,1,4,5,0,-1,-2],[-1347,-1355,-7,0,-1,2,10,1,2,-1,-4,-2],[-1347,-1338,-5,0,3,3,4,-2,-2,-1],[-3600,-336,3,2,1,-1,-4,-4,0,3],[3600,-339,-2,0,2,3,0,-3],[3096,986,-4,0,0,2,4,5,0,-7],[1186,1626,-14,1,9,1,5,-2],[1088,1609,-12,1,2,2,10,-3],[1223,1619,-22,1,28,2,2,-1,-8,-2],[1070,1604,-26,1,20,3,13,-3,-7,-1],[1142,1607,0,-3,-2,-3,-26,1,6,2,1,3,21,0],[1194,1599,-16,1,13,2,7,-2,-4,-1],[-1510,-975,-2,0,-1,3,3,5,-1,6,3,1,5,-12,-7,-3],[-1506,-1014,-3,-1,0,5,7,0,-4,-4],[-1488,-1058,15,-3,10,-6,-22,5,-9,7,6,-3],[-1394,-1098,25,-1,1,-2,-4,-2,6,-2,5,-8,-16,4,-1,4,-6,2,-3,-3,3,-4,-5,2,-11,5,2,5,4,0],[-1502,-977,-6,-6,-5,-1,3,2,-3,3,1,2,10,0],[-1202,-1028,-3,2,4,0,-1,-2],[1075,253,15,-2,-16,-5,-8,5,5,3,4,-1],[1067,485,-3,1,4,2,-1,-3],[1174,404,-1,3,5,7,1,-4,-5,-6],[1124,538,-5,-4,-13,-1,9,3,0,3,9,1,2,-1,-2,-1],[1079,484,-6,-1,4,2,2,-1],[840,334,1,2,2,-2,0,-3,-5,3,-2,3,1,3,3,-6],[803,314,5,-2,-8,0,-1,2,2,0,-2,1,0,3,4,-4],[1012,518,0,-2,-3,3,0,6,3,0,0,-7],[965,592,-3,4,2,4,3,-4,-2,-4],[3369,-336,-5,0,-1,3,6,-3],[3366,-327,-7,2,4,3,3,-5],[3369,-351,3,-3,-2,-2,-7,2,6,3],[3358,-309,-5,0,7,3,-2,-3],[3335,-297,1,-6,6,4,2,-10,-2,-3,-7,-1,-2,5,-2,13,1,2,3,-4],[3348,-322,9,-7,-8,-2,-2,8,-4,1,2,4,3,-4],[3198,-171,-19,10,-10,10,20,-10,8,-6,1,-4],[3150,-147,-1,-2,-7,3,-13,13,12,-5,3,-5,6,-4],[2423,121,5,-1,-2,-3,-8,2,5,2],[-1502,-957,-2,2,5,1,-3,-3],[-1473,-896,-3,5,3,-1,0,-4],[-1491,-972,-7,-1,-6,14,7,2,6,-15],[-1291,-1094,15,-1,-17,-3,-2,1,4,3],[-1220,-1036,3,0,-2,-3,-4,2,3,1],[-1458,-1070,0,-2,8,0,6,-4,-4,-4,-9,-2,-2,1,4,4,-6,0,-1,-3,-2,0,-2,5,-11,4,8,3,11,-2],[-1342,-1103,-5,-3,-3,2,-11,0,-5,4,21,0,3,-3],[-1420,-1097,4,-2,8,1,2,-4,-4,-2,-14,6,-4,-1,0,2,8,0],[-1346,-1116,-5,2,4,2,1,-4],[-1491,-1026,-1,-2,-9,0,-5,-4,3,6,12,0],[-1501,-1006,-8,-1,2,7,9,-2,1,-2,-4,-2],[-1496,-1033,0,-3,5,-3,-3,-7,-3,1,-5,9,6,3],[-1428,-1081,8,-1,-3,-5,-6,2,-10,-1,-5,5,4,3,12,-3],[-1475,-888,-5,-4,5,-13,-7,-1,0,2,-10,11,2,4,8,1,2,5,6,-2,-1,-3],[-1486,-914,-8,1,4,7,4,3,1,-9,-1,-2],[-1471,909,-8,0,10,5,-2,-5],[-1474,912,-3,-1,6,3,-3,-2],[-1219,910,-3,1,4,0,-1,-1],[-1238,946,3,-1,-5,0,1,3,11,5,-10,-7],[-1335,894,-3,-1,2,3,1,-2],[-1364,887,-4,-1,2,3,2,-2],[2277,-142,-14,-2,-8,3,2,3,23,1,2,-3,-5,-2],[-3147,37,2,-2,-7,3,3,-1,0,3,2,-3],[-2780,-194,3,-1,-4,-2,-2,2,3,1],[-2986,-354,2,-1,0,-2,-8,2,-1,4,5,1,2,-4],[-2801,-178,-3,-1,-1,3,4,0,0,-2],[-3447,-269,3,-5,0,-2,-7,0,-5,6,9,1],[-3187,78,2,-2,-3,1,1,1],[-3429,-281,-9,1,-3,3,9,-1,3,-3],[-3396,-382,-3,1,2,2,1,-3],[2692,148,-2,3,3,3,-1,-6],[2895,265,-2,4,5,3,-3,-7],[3570,-379,-11,-3,8,3,3,0],[3352,-285,-3,-1,-1,2,2,1,2,-2],[3350,-278,-2,2,2,2,0,-4],[3390,-391,-3,-1,-2,5,5,-4],[3387,-379,-7,2,0,4,3,0,4,-6],[3360,-429,3,0,-1,-3,-3,-1,-3,5,4,1,0,-2],[3348,-423,-7,3,3,4,-3,2,5,-1,2,-8],[3323,-215,-7,-1,4,3,3,-2],[3212,-236,-12,4,0,3,12,-7],[3215,-166,5,-6,-1,-4,4,-3,4,-13,-12,13,-3,12,3,1],[3234,-208,8,-1,5,-7,-9,1,-7,4,-5,7,8,-4],[3231,-193,0,-2,-3,1,-1,7,4,-6],[3184,-182,-3,0,2,2,1,-2],[3203,-180,5,-3,-6,1,1,2],[3155,-165,3,-5,-2,-2,-4,3,-1,4,-7,0,6,6,5,-6],[3162,-174,-3,-1,-1,4,4,0,0,-3],[3148,-174,-4,3,4,3,0,-6],[3134,-158,-4,4,1,3,5,-3,-2,-4],[3143,-162,-4,2,1,3,4,-2,-1,-3],[3117,-142,-3,0,1,3,2,-3],[3166,136,-2,0,-1,3,3,0,0,-3],[3511,-726,-4,2,1,2,3,-4],[3478,-817,-2,-1,0,2,3,2,-1,-3],[-3524,-875,-4,-2,-2,2,3,-6,-3,-1,-3,1,2,4,-6,1,13,1],[3324,-1015,1,-2,-7,1,4,5,3,0,-1,-4],[3363,-937,-2,-2,4,-2,-15,-4,6,7,0,4,7,-3],[2742,-316,-3,2,1,2,2,-4],[2652,-226,-2,5,2,2,0,-7],[2981,-406,-2,0,1,3,1,-3],[2926,-365,0,-5,-4,5,4,0],[2846,-214,-2,-1,-1,2,3,-1],[2790,-331,-7,-3,3,5,6,1,2,-2,-4,-1],[2789,-342,1,2,1,-2,-2,0],[2734,-276,4,0,-3,-5,4,-3,-1,-2,-11,2,2,7,4,3,1,-2],[2725,-276,-3,0,2,3,1,-3],[2609,-234,3,-2,-11,0,5,9,3,-7],[2612,-228,13,4,6,-5,-12,-10,-9,7,-3,8,5,-4],[2504,-292,-2,0,1,3,1,-3],[2309,-416,-3,-1,3,4,0,-3],[2264,-521,-5,5,0,5,5,-10],[2947,-868,-1,-2,-4,1,4,3,1,-2],[2949,-865,-3,2,1,1,2,-3],[2879,-802,-2,4,3,6,3,-7,-4,-3],[2967,-806,2,-3,-1,-1,-8,2,7,2],[2960,-795,6,-5,0,-3,-4,-2,-7,8,5,2],[2752,-715,7,0,3,-2,-9,-1,-4,-4,-14,1,-4,3,2,3,14,3,5,0,0,-3],[3071,-549,-2,-5,0,6,2,-1],[3062,-515,-2,4,1,7,4,4,-2,4,2,1,2,-6,-5,-14],[3023,-470,2,-6,-4,5,2,1],[2342,158,-1,-2,-2,2,1,3,2,0,0,-3],[2398,210,-2,-1,1,4,3,-2,-2,-1],[2397,231,0,-3,-2,1,2,2],[2402,243,3,1,1,-4,-6,0,-2,6,4,-3],[2401,234,-2,0,-2,5,4,-1,0,-4],[2453,209,-2,0,0,3,3,3,-1,-6],[2467,189,1,10,13,26,-1,-17,-6,-5,-7,-14],[2492,196,-10,-4,-3,0,-3,4,11,7,5,-2,0,-5],[2474,185,-2,-3,-2,2,4,1],[2405,105,-9,-4,7,6,2,-2],[2442,129,-3,-1,-2,5,4,2,5,-2,-4,-4],[2521,195,1,6,1,-5,-2,-1],[2514,198,-4,4,3,7,1,-11],[2438,271,4,-2,-2,-5,-3,3,1,4],[2442,247,-2,-5,-2,5,2,5,3,1,-1,-6],[2453,246,-5,3,4,1,1,-4],[2474,246,7,-7,0,-4,-12,9,-6,-5,2,13,9,-6],[2487,273,-4,-2,-2,2,3,9,4,-5,-1,-4],[2441,300,-2,-7,-3,6,5,1],[2438,378,-2,-1,3,3,-1,-2],[2430,387,1,-2,-4,2,3,0],[2960,-117,-4,4,0,3,5,-2,-1,-5],[2943,-109,-3,3,3,2,0,-5],[2920,-95,-2,2,2,2,0,-4],[2941,-39,8,-1,-5,-4,-13,0,2,5,8,0],[3093,-109,-2,7,2,2,2,-4,-2,-5],[3053,-63,0,-1,-2,2,2,-1],[2995,-31,-4,2,1,2,3,-4],[3009,-53,-6,0,-4,4,6,1,4,-1,0,-4],[3022,-200,4,1,-1,-5,-6,2,-4,8,7,-6],[3007,-190,-5,3,2,3,3,-6],[3011,-187,5,-1,2,-5,-9,1,0,5,2,0],[3022,-175,-2,5,2,2,0,-7],[3053,-179,6,-2,0,-3,-5,1,-4,3,3,1],[3071,-230,4,-2,-7,1,-4,5,7,-4],[2872,-170,-6,3,6,-1,0,-2],[2708,-13,10,-2,9,-7,-4,-2,-5,0,-3,8,-2,-2,-5,5],[2709,-32,29,-4,-13,-2,-16,6],[2699,-22,-2,2,2,0,0,-2],[2778,-168,-7,2,5,3,2,-5],[2607,-34,1,-5,-3,-2,-10,4,12,3],[2620,-26,-4,1,-3,6,8,1,-1,-8],[2613,-11,-4,1,3,2,1,-3],[2616,0,10,-3,-1,-4,-6,0,-5,5,4,-6,-13,4,2,3,9,1],[2569,41,-3,0,-2,5,8,6,0,-8,-3,-3],[2545,-10,-3,0,1,4,3,0,-1,-4],[2546,-16,-3,1,1,3,2,-4],[2551,-6,3,-3,-2,-3,5,-2,0,-3,-8,1,0,3,-3,3,0,3,5,1],[2563,-33,-15,0,5,6,10,-6],[2695,-114,-1,-12,-5,-1,-6,6,4,4,-3,3,3,0,4,5,4,-5],[2691,-129,-5,-8,-4,0,0,8,2,0,-2,5,9,-5],[2659,-118,3,12,0,-6,-3,-6],[2656,-117,-2,-1,-1,6,3,-5],[2571,-72,-3,-1,1,3,2,-2],[2565,-73,-6,-1,6,4,0,-3],[2464,-91,0,-5,-3,1,-2,-8,5,-4,-5,-1,-3,-5,-3,0,-1,3,3,6,2,12,5,4,2,-3],[2453,-105,-2,-3,-5,2,1,11,7,3,1,-7,-2,-6],[2441,-109,-5,4,2,4,3,-2,0,-6],[2465,-82,-3,-3,-3,4,5,1,1,-2],[2521,-49,-4,7,1,3,3,-10],[2520,-36,7,0,-8,-2,-10,-1,-1,2,12,1],[2499,-34,5,0,2,-4,-18,-2,-1,3,1,4,11,-1],[2464,-23,1,-5,4,3,1,-4,-5,0,-2,-3,0,6,-5,-6,-2,3,2,5,6,1],[2437,-8,1,-2,-5,-1,4,3],[2536,81,-2,0,2,4,-1,6,3,-5,-2,-5],[2513,69,-3,0,-1,6,4,-6],[2411,-126,-1,-3,-1,5,1,8,1,-10],[2617,-166,3,4,4,-1,-7,-3],[2626,-160,-4,0,1,6,10,12,2,-2,-1,-5,-8,-11],[2597,-159,-3,-2,-2,5,4,0,1,-3],[2573,-144,-2,1,2,2,0,-3],[2556,-162,6,-1,-2,-2,-4,3],[2548,-152,-1,2,3,-1,-2,-1],[2536,-153,-7,-6,-8,1,-5,-2,3,7,13,2,4,-2],[2468,-206,-2,1,3,2,-1,-3],[2459,-218,-2,0,0,3,10,6,1,-4,-9,-5],[2438,-212,-4,1,6,2,-2,-3],[2491,-163,10,-1,2,-3,-14,-2,-1,4,3,2],[2486,-167,-3,-4,-4,2,6,5,1,-3],[2479,-165,-8,-6,-6,0,5,5,-2,0,7,2,4,-1],[2466,-167,-5,-1,3,3,2,-2],[2389,-175,0,6,2,-1,-2,-5],[2308,-139,-4,0,1,2,5,-1,-2,-1],[2254,-116,-2,0,2,1,0,-1],[2358,81,-3,-1,-2,5,5,-1,0,-3],[2353,66,-2,3,3,-1,-1,-2],[2326,-77,-4,-4,-2,7,2,7,3,2,1,-12],[2194,-24,-5,-2,1,6,5,-1,-1,-3],[2178,58,-2,0,2,2,0,-2],[2166,74,-4,0,3,2,-5,4,5,4,3,-4,-2,-6],[2115,57,-1,4,3,-1,-2,-3],[2034,42,0,-6,-4,-1,-2,5,6,2],[2049,20,-3,2,-1,6,4,-3,0,-5],[2050,29,0,-2,-10,5,10,-3],[2061,15,-11,2,0,5,10,-5,1,-2],[2063,17,-9,4,1,2,8,-6],[2066,11,-3,0,1,3,2,-3],[2080,24,3,-1,-2,-3,-2,1,1,3],[2092,24,1,-3,-1,-4,-3,4,-4,-1,2,4,5,0],[2096,-4,4,-2,-2,0,-9,2,2,4,5,-4],[2089,-7,3,-2,-5,-4,-2,4,4,2],[2075,-7,-6,0,2,2,4,-2],[2164,-60,-3,-5,-4,3,-5,-2,1,13,11,-3,0,-6],[2105,-133,-3,1,3,2,0,-3],[1950,29,9,-10,-3,-8,-2,1,-12,17,5,2,3,-2],[2047,-110,-5,4,5,-1,0,-3],[2008,-64,1,-3,-2,2,-3,5,0,4,5,-4,-1,-4],[2004,-55,-4,-1,0,5,4,-4],[1997,-47,-5,2,-1,4,6,-6],[1983,-36,-6,4,-5,8,2,5,5,0,6,-14,-2,-3],[1969,-11,-3,0,3,6,-3,5,5,-5,-2,-6],[1947,42,-5,2,4,0,1,-2],[1929,47,-13,6,-2,4,4,1,10,-8,1,-3],[2343,143,-1,-1,-1,3,4,2,-2,-4],[640,924,-9,1,-1,2,10,-3],[458,1177,-7,-3,-3,3,-7,2,12,3,5,-2,2,-3,-2,0],[467,1171,-6,1,6,1,0,-2],[716,1304,0,-4,-5,3,5,1],[538,1573,-10,3,12,-2,-2,-1],[581,1578,-23,-1,12,2,11,-1],[1001,1601,-10,2,14,1,-4,-3],[1028,1599,-26,1,17,2,9,-3],[650,1602,-20,0,43,2,-23,-2],[1156,1631,15,-3,-14,-1,3,-2,-11,-2,-13,2,-22,-1,-5,2,47,5],[1094,1622,60,-6,-28,-3,-33,2,-12,2,13,5],[1015,1621,-8,1,11,1,-3,-2],[1172,1621,7,-4,-6,-2,-14,1,-15,4,17,2,11,-1],[1166,1634,-8,0,5,3,25,0,-22,-3],[225,1572,17,-7,-20,4,-11,9,8,-1,6,-5],[384,1488,-8,2,8,0,0,-2],[1063,1425,1,-2,-4,-4,-15,7,10,2,8,-3],[1493,1457,-11,3,6,3,11,-2,-4,0,-2,-4],[1553,1446,-16,0,18,7,12,-3,-14,-4],[1590,1454,-17,3,10,5,8,-4,-1,-4],[1733,1500,9,-1,-3,-2,-11,0,-3,1,2,1,6,1],[1643,1508,1,-1,-4,-2,-10,2,10,3,3,-2],[1931,1526,-5,-4,-20,2,25,2],[1926,1541,-21,-1,26,4,0,-1,-5,-2],[1790,1544,-7,1,9,1,-2,-2],[1525,1593,27,-3,-19,0,-10,2,-2,1,4,0],[1601,1617,-21,0,16,2,13,0,-8,-2],[1831,1623,-7,-2,-26,2,33,0],[2125,1564,-4,1,13,1,-9,-2],[2148,1545,-3,1,2,1,7,-2,-6,0],[2250,1532,3,-2,-2,-1,-12,4,11,-1],[2491,1477,-4,2,6,-1,-2,-1],[2719,1508,-10,0,5,9,9,-5,-4,-4],[2983,1533,-15,0,20,3,-5,-3],[2724,1478,-16,7,13,-3,4,-2,-1,-2],[2759,1430,-5,-2,-13,3,18,-1],[3384,1392,-28,5,11,3,21,-2,0,-2,-4,-4],[3273,1172,-4,0,6,4,0,4,16,4,1,-6,-19,-6],[3333,1097,0,-3,-18,12,11,0,-1,-3,8,-6],[3128,1013,-5,2,6,2,-1,-4],[3118,1006,-10,-5,-4,4,10,3,8,7,-4,-9],[3040,938,-6,-1,12,6,-6,-5],[2994,913,-5,-1,4,5,13,7,5,0,-17,-11],[2972,906,-19,-6,-15,-12,7,9,13,8,0,3,3,-3,5,1,9,5,2,-4,-5,-1],[3012,1180,-3,1,4,2,2,-1,-3,-2],[2759,1102,5,-1,-10,-8,-5,4,-4,-1,7,8,7,-2],[2744,1102,-3,-3,-7,0,10,3],[2934,875,-2,1,6,0,-4,-1],[2924,890,6,-3,-12,-5,-6,-5,-1,-4,-2,2,15,15],[2486,490,-3,-3,-1,2,4,1],[2478,486,-4,0,1,2,4,-1,-1,-1],[2509,495,-4,0,1,2,3,-2],[2565,533,-8,-4,-1,-6,-3,-1,5,12,4,-1,3,5,0,-5],[2580,554,-2,1,0,3,2,-4],[2589,564,-2,-1,-4,2,11,5,-5,-6],[2612,605,-3,0,-1,3,5,0,-1,-3],[2619,608,-2,1,4,8,-2,-9],[2573,656,5,-3,-4,-1,-1,4],[2602,645,-3,0,1,5,3,1,1,-4,-2,-2],[2608,648,-3,1,4,1,-1,-2],[2667,724,-2,0,-1,2,2,1,1,-3],[2767,756,-2,1,1,2,-1,3,5,4,-1,-4,2,-1,-4,-5],[2790,842,-1,2,2,1,-1,-3],[2699,686,-3,-2,-3,2,7,5,-1,-5],[2582,657,-2,2,2,4,2,-3,-2,-3],[2590,664,-3,0,4,3,-1,-3],[2596,675,-2,0,0,2,2,-2],[2586,682,-2,1,0,3,3,0,-1,-4],[2588,687,-3,0,4,7,-1,-7],[2645,679,4,-1,-5,-1,1,2],[2368,490,1,-2,-3,1,2,1],[2575,696,-2,-1,-3,2,4,3,1,-4],[2561,696,0,-2,-3,1,-1,3,4,-2],[2527,664,-4,2,4,3,8,2,4,-2,-5,-4,-7,-1],[2525,687,-3,2,5,2,-2,-4],[2530,755,-1,-3,-2,3,3,0],[2437,630,-7,1,-6,5,13,-6],[2446,599,-5,1,-2,3,7,-2,0,-2],[2396,509,-2,0,0,4,3,-1,-1,-3],[2208,422,2,0,0,-3,-4,1,2,2],[2152,424,-4,-2,2,3,2,-1],[2150,419,-2,-1,3,3,-1,-2],[2081,208,-1,-7,-3,6,4,1],[2049,240,-3,0,0,3,3,-3],[2079,27,-6,0,3,2,3,-2],[2084,55,-1,0,1,2,0,-2],[2006,106,-2,0,1,3,1,-3],[1997,129,1,-2,-3,-2,-2,3,4,1],[2001,192,-2,-4,0,3,2,1],[1968,158,-2,-2,0,7,3,-1,-1,-4],[1878,137,-1,-2,-4,5,3,5,2,-8],[1850,211,-3,0,0,4,3,3,0,-7],[1854,228,-2,0,1,2,1,-2],[1854,231,-3,6,5,8,-2,6,3,16,4,4,0,-7,-3,-5,2,-8,-5,-11,-1,-9],[1964,219,1,-4,-3,3,2,1],[1970,238,-1,4,3,-3,-2,-1],[1971,235,0,-4,-2,0,-1,5,3,-1],[1961,248,-1,-2,-1,1,2,1],[1968,252,1,-3,-3,-2,0,7,2,-2],[1951,325,-1,1,1,4,0,-5],[1890,319,-2,-2,0,3,4,4,-2,-5],[1874,374,-4,3,5,0,-1,-3],[1874,391,5,-2,-1,-2,-3,0,-2,3,1,1],[1823,443,-2,-1,1,8,1,-7],[1831,448,-3,1,1,3,2,-4],[1816,442,-6,-1,4,6,-4,10,3,-1,4,-6,-1,-8],[-179,1417,12,6,7,-1,-19,-5],[-3112,380,-6,1,-3,14,5,5,-1,6,13,-6,8,-10,-16,-10],[-3144,424,10,-1,-3,-2,-9,1,2,2],[-3130,419,4,0,6,-4,-8,-3,-2,4,-4,2,1,3,3,-2],[-3156,429,2,-3,-8,0,-3,6,6,2,3,-5],[-3187,439,-5,-1,-4,3,4,3,5,0,0,-5],[-3137,415,-2,0,-2,3,3,0,1,-3],[3595,1038,-5,2,3,1,3,-2,-1,-1],[3548,1038,-3,0,8,4,-5,-4],[3474,1047,-6,1,8,2,-2,-3],[3456,1060,13,-3,-10,-2,-9,4,6,1],[-3455,1209,10,-3,-8,1,-8,3,3,2,3,-3],[-3214,1106,3,2,1,-4,-6,-1,-1,4,2,1,1,-2],[-3246,1097,-3,2,4,1,-1,-3],[-3197,1103,-8,-5,2,4,5,3,1,-2],[-3190,1103,-3,-1,2,2,1,-1],[-3317,1081,-5,2,4,1,4,-2,-3,-1],[-3311,1083,-2,2,5,-1,-3,-1],[-3359,1067,-23,-10,8,8,6,1,2,4,9,0,-2,-3],[-3332,1078,7,1,-6,-4,5,-1,-24,-8,-6,0,13,5,3,3,4,-1,0,2,-6,1,1,3,8,1,1,-2],[-3449,1045,-3,0,3,3,3,-1,-3,-2],[-3471,1043,11,-1,-17,-1,-3,1,9,1],[-3494,1041,-12,-1,20,4,-3,2,6,2,3,-1,-4,-3,2,-1,-12,-2],[-3532,1037,3,-2,-10,-3,5,8,3,-1,-1,-2],[-3543,1034,-10,0,10,5,0,-5],[-3558,1033,-3,0,1,2,-4,3,11,-1,-5,-4],[1474,-1063,-5,-1,-4,4,9,-3],[1386,-981,-3,3,4,0,-1,-3],[757,-939,-5,1,4,1,1,-2],[557,719,-3,0,0,4,11,6,-3,-8,-5,-2],[543,709,-2,3,3,4,-1,-7],[540,739,-2,0,0,3,2,-3],[511,739,-4,2,4,3,0,-5],[506,741,-4,0,3,2,1,-2],[510,728,-3,-1,1,2,2,-1],[537,756,4,-2,-9,0,5,2],[487,752,-1,0,2,2,-1,-2],[500,755,-6,4,5,-1,1,-3],[505,752,-2,-1,-3,3,5,-2],[522,764,-4,1,2,2,-3,4,6,0,-1,-7],[528,787,4,-6,-3,-2,-7,3,3,2,-4,-2,-4,2,6,3,5,0],[494,776,-3,0,-1,4,4,-4],[509,800,-2,-4,-6,1,0,3,8,0],[495,812,-5,2,4,2,1,-4],[519,803,-6,0,5,2,1,-2],[-322,221,-3,1,4,2,-1,-3],[-327,394,-2,-2,-1,2,3,3,0,-3],[-344,657,10,-2,-6,-2,-4,2,0,2],[-327,568,-1,-5,-5,-3,-5,7,16,5,-5,-4],[-274,578,-3,-1,1,4,7,4,-1,-5,-4,-2],[-284,563,-6,-1,5,2,5,10,3,1,-2,-10,-5,-2],[-251,149,-8,2,7,2,1,-4],[-308,563,-1,-7,-4,-1,-3,3,2,5,6,0],[-503,339,-3,0,-1,3,6,2,1,-2,-3,-3],[-498,336,-4,1,3,1,1,-2],[-344,560,-3,2,2,2,3,-2,-2,-2],[-318,229,-2,1,1,2,1,-3],[-320,238,-1,-3,-2,2,3,1],[-358,556,-2,-3,-3,2,5,1],[-458,325,4,-2,0,-2,-5,0,1,4],[-486,297,-3,0,-1,3,3,0,1,-3],[-357,570,-3,5,1,2,5,-3,-3,-4],[-482,332,-4,-2,-2,2,6,0],[-458,333,-2,1,1,3,1,-4],[-464,303,0,3,2,-1,-2,-2],[-469,300,-5,-1,-1,8,6,-7],[890,-242,0,-5,-6,4,6,1],[904,-260,-3,2,1,5,2,-2,0,-5],[869,-238,-4,3,1,8,3,-11],[794,-160,-2,1,6,6,-4,-7],[790,-123,1,-5,-1,-1,-6,6,2,9,4,-9],[1153,-410,-7,1,7,9,3,-4,-3,-6],[1116,-427,-9,2,-2,4,1,3,7,0,4,-5,-1,-4],[967,-267,-3,-1,0,3,2,1,1,-3],[-114,-320,-2,0,2,2,0,-2],[797,-98,-2,-11,-2,2,0,8,4,1],[175,75,3,0,1,-2,-5,-9,-4,1,-1,4,6,6],[133,2,-3,-1,-1,4,5,3,-1,-6],[149,31,-2,1,1,2,1,-3],[146,88,-3,0,2,3,1,-3],[-883,-463,-4,0,2,2,2,-2],[-972,-528,-1,2,2,3,-1,-5],[-970,-555,-1,4,3,3,-2,-7],[-905,-478,-4,0,3,3,1,-3],[219,674,-5,1,1,3,5,-2,-1,-2],[-88,1084,-8,-3,7,7,2,-3,-1,-1],[-102,1109,-5,1,0,3,3,1,2,-5],[-116,1127,-10,-1,3,4,-3,1,4,2,7,-3,-1,-3],[-123,1119,1,-6,-4,-1,0,4,-4,-2,2,3,5,2],[-119,1116,-2,2,6,4,-4,-6],[-21,1210,-2,2,1,2,2,0,-1,-4],[-26,1211,5,-2,-5,-11,0,5,-7,3,6,1,-4,3,4,2,1,-1],[-16,1216,-2,-2,0,2,2,0],[-84,1066,2,-1,-5,-2,-4,5,7,-2],[-59,1175,-2,1,3,1,-1,-2],[-61,1181,6,-2,-9,0,-3,1,1,3,5,-2],[-144,1243,3,-2,-3,0,-4,2,4,0],[-133,1245,0,-3,-4,0,2,-3,-8,7,10,-1],[-128,1245,-3,-1,0,3,3,-2],[-124,1167,-7,-5,3,-2,-11,-5,-3,1,5,2,-4,2,0,4,6,0,-1,2,11,4,1,-3],[-123,1150,0,-4,10,-1,-6,-4,-2,3,-5,0,-9,5,8,4,4,-3],[-144,1154,2,-1,-2,-2,-6,1,6,2],[-145,1142,-3,1,0,5,3,-1,0,-5],[400,1207,5,-1,-1,-2,-9,-2,-1,3,3,-1,-1,4,4,-1],[424,1265,4,0,-3,-2,-3,3,2,-1],[331,1126,-3,0,0,5,12,15,2,0,-11,-20],[302,1100,-8,2,0,3,9,-2,-1,-3],[274,1088,0,-2,-7,-1,-4,2,1,4,4,3,6,-6],[251,1099,-9,-1,3,3,6,-2],[227,1098,8,-2,0,-2,-6,-1,-8,2,0,4,6,-1],[201,1098,-5,0,-1,3,6,-3],[215,1095,-3,2,7,6,-4,-8],[166,1096,2,5,0,-3,5,0,-7,-2],[-24,918,0,-2,-4,5,4,-3],[-21,1014,-4,-2,-6,1,5,2,5,-1],[98,1061,-4,0,4,3,0,-3],[208,857,0,-3,-6,2,6,1],[170,781,-2,-2,-1,3,3,-1],[86,797,-9,2,0,2,7,0,2,-4],[29,778,-5,0,3,4,5,0,-3,-4],[-623,788,-3,0,1,2,2,-2],[-541,773,-7,2,5,1,2,-3],[-573,770,-4,2,3,1,1,-3],[-563,769,-6,-1,-2,2,8,-1],[-513,757,9,0,-5,-3,-6,1,-2,3,4,-1],[291,717,-2,-1,-2,4,4,-3],[296,900,-7,2,2,3,5,-5],[290,893,-4,5,1,5,3,-10],[412,768,3,-7,-8,3,4,6,1,-2],[418,756,2,-2,-4,-1,-4,4,2,2,4,-3],[414,772,-3,0,3,5,0,-5],[402,789,-4,0,-5,6,5,0,-1,-2,5,-4],[461,724,-3,0,1,4,2,-4],[79,1035,2,-2,-2,0,-5,1,5,1],[-1020,1391,-5,0,-2,6,13,0,-4,-2,-2,-4],[-741,1311,-3,0,0,3,5,-1,-2,-2],[-1071,1421,-8,2,7,3,3,-3,-2,-2],[-1100,1456,-11,-5,-13,3,24,2],[-1034,1417,-9,1,4,2,5,-3],[-925,1216,-3,-3,-8,3,12,3,-1,-3],[-2522,987,1,-2,-4,1,3,1],[-2448,948,-2,-1,0,3,2,-2],[-2451,963,3,-5,-7,7,2,3,2,-2,-3,-1,3,-2],[-2533,992,-6,2,1,3,3,0,2,-5],[-2504,1002,-3,4,1,2,5,-4,-3,-2],[-2401,678,-4,2,4,1,0,-3],[-2398,682,7,-1,-5,-2,-2,3],[-2367,668,1,-2,-3,0,-2,3,4,-1],[-1295,646,-2,-1,3,3,-1,-2],[-1410,828,-7,-1,5,2,2,-1],[-1425,830,-2,-1,2,4,0,-3],[-1400,825,-5,1,4,2,1,-3],[-1511,705,-3,-1,3,2,1,9,-1,-10],[-1943,523,-5,13,0,8,5,-21],[-1698,593,-4,0,7,2,-3,-2],[-1836,590,-4,2,3,1,1,-3],[-1553,485,-2,-2,4,0,-1,-8,-3,0,-5,9,7,1],[-1553,439,-5,3,5,-1,0,-2],[-1545,518,-3,3,3,2,0,8,-5,6,-9,1,8,0,10,-7,-4,-13],[-1481,454,-4,0,-1,3,5,-3],[-1489,481,-2,-2,0,3,2,-1],[-1461,424,-2,-4,-11,0,4,4,5,-1,4,3,0,-2],[-1484,444,7,11,0,-4,-7,-7],[-1533,510,10,-7,0,-10,-3,3,2,0,1,6,-4,4,-9,3,2,2,1,-1],[-1497,458,-7,5,1,2,-3,8,9,-15],[-1506,484,-4,-1,2,2,-6,9,8,-10],[-1558,443,-3,1,1,2,2,-3],[-1555,494,0,-5,-6,-3,-2,4,-6,3,4,0,2,11,8,-10],[-1651,431,-8,-2,-5,3,5,0,-3,4,2,3,6,-1,3,-7],[-1570,535,12,-1,-17,-4,-5,4,4,-2,4,4,2,-1],[-1608,503,-4,-4,5,7,2,1,-3,-4],[-1739,406,-1,4,5,2,-4,-6],[-1218,276,-1,-2,-2,3,3,5,0,-6],[-1217,290,-4,-1,1,3,-4,5,5,-2,2,-5],[-1220,203,-18,-2,8,4,0,7,-3,2,11,3,4,0,-3,-4,1,-10],[-1364,243,-1,-2,-2,5,3,-3],[-1190,262,-2,0,-1,4,4,-3,-1,-1],[-1277,223,-1,-5,-10,2,11,3],[-1234,341,-4,1,2,1,2,-2],[-1226,305,-2,0,-1,8,3,-2,0,-6],[-1227,325,-3,0,1,5,6,-5,-4,0],[-1232,320,-3,1,0,6,4,-2,-1,-5],[-1223,263,-2,3,2,1,0,-4],[-1461,449,6,-2,-8,1,2,1],[-1375,241,-5,2,-3,5,8,-7],[-1447,437,4,-1,-4,-1,0,2],[-3218,1172,-5,1,9,3,-4,-4],[-3060,1143,-7,-2,1,3,6,-1],[-3050,1170,-3,1,6,1,-3,-2],[-3111,1116,-4,1,3,1,1,-2],[-3084,1130,-2,1,4,1,-2,-2],[-2928,1209,6,-1,-10,-3,-2,3,6,1],[-2955,1196,-2,0,1,2,12,9,5,-1,-16,-10],[-2960,1201,-5,0,3,2,4,-1,-2,-1],[-2953,1209,-3,-5,-2,2,2,3,3,0],[-2959,1217,-4,0,2,1,2,-1],[-2657,1098,5,0,-2,-4,-2,0,-13,12,7,-2,5,-6],[-2680,1137,5,-4,-2,-1,-2,-9,-5,-1,0,6,2,1,-4,3,-1,5,4,2,3,-2],[-2666,1111,-7,-6,-2,5,9,1],[-2627,1102,2,-4,-4,0,-3,2,0,5,5,-3],[-2655,1130,-4,1,2,5,6,-4,-4,-2],[-2642,1122,-1,-3,-4,0,-7,5,6,6,7,-5,-1,-3],[-2656,1125,-5,2,8,2,-3,-4],[-2619,1090,1,3,3,-1,-4,-2],[-2605,1079,-3,-2,-6,1,5,4,4,-3],[-2597,1063,-13,8,2,1,9,-3,4,-4,-2,-2],[-2559,1029,-3,1,0,3,2,1,1,-5],[-2567,1048,-2,6,4,2,-2,-8],[-2583,1062,-3,1,1,4,2,-5],[-1220,177,-1,2,3,2,1,-2,-3,-2],[-1603,-59,-2,-1,0,5,7,1,-5,-5],[-1037,-29,-2,0,8,16,6,2,2,-2,-3,-7,-11,-9],[-1578,25,-2,1,2,1,0,-2],[-890,-59,-2,-2,2,7,0,-5],[-775,-262,2,4,1,-2,-3,-2],[-898,-26,-2,-1,0,2,2,-1],[-995,5,-3,-5,-9,1,2,4,10,0],[-1006,39,-3,-1,-1,5,3,0,1,-4],[-1013,-3,-6,-4,-2,2,4,4,4,-2],[-989,-2,-8,0,7,4,3,-2,-2,-2],[-1009,3,0,-3,-4,1,1,3,5,8,-2,-9],[-1003,8,-2,-1,-1,3,5,3,-2,-5],[-1807,-15,-4,3,6,2,1,-3,-3,-2],[-1788,-18,-4,0,6,4,-2,-4],[-1632,147,-5,2,1,3,1,0,3,-5],[-1828,-9,-4,0,-1,3,4,1,1,-4],[-1825,0,9,-15,-7,-5,-4,0,-3,3,8,6,-5,5,-2,6,-3,0,5,3,2,-3],[-1812,-7,-5,2,1,2,4,-4],[-2186,-543,-3,0,1,2,2,-2],[-2130,432,-2,-1,-1,3,3,-2],[-2211,500,-1,-2,-2,4,3,-2],[-2263,581,-7,5,-2,5,8,-5,1,-5],[-2303,561,-4,1,2,5,2,-6],[-2222,520,-2,-3,0,4,2,-1],[-2244,580,-2,-5,-4,2,2,7,2,1,2,-5],[-2241,491,-5,5,3,10,-1,-9,3,-6],[3340,-904,0,-2,-2,1,2,1],[2459,148,-3,-2,0,3,3,-1],[2492,230,-5,3,3,1,2,-4],[2351,-167,-1,3,3,1,-2,-4],[1400,1330,-11,4,13,0,-2,-4],[1937,1524,-2,0,2,3,4,-1,-4,-2],[2003,1592,-5,0,3,2,5,-1,-3,-1],[3229,1378,-6,4,-1,6,8,5,2,-3,-5,-3,2,-9],[2425,562,-2,1,1,1,1,-2],[2280,444,-3,1,4,2,-1,-3],[-1732,1420,19,3,11,0,6,-2,2,12,-13,1,-11,6,12,5,20,-4,-11,5,5,2,-15,0,-6,6,8,5,20,-3,-24,6,21,7,12,-1,-2,3,10,2,36,1,5,-2,4,-6,11,-4,0,-3,6,-4,-19,-9,13,3,-7,-5,5,-2,-4,-1,-1,-3,15,6,6,0,-4,3,5,2,17,-4,0,-4,8,-3,-5,4,3,5,24,-3,-16,3,-4,2,2,2,23,4,41,-6,3,-4,-17,-11,15,7,18,0,-1,-4,-18,-3,10,0,-6,-10,10,9,13,2,3,-1,-10,-6,10,4,10,-6,-2,5,8,3,25,-4,8,-3,1,-2,-29,-8,18,4,22,0,0,-3,-2,-2,-23,-7,12,1,-3,-7,9,9,9,3,12,2,16,-2,16,-5,-34,-9,25,3,-4,-4,5,-1,10,3,-2,2,6,2,14,-5,4,-5,-17,-1,-25,-5,15,2,25,-3,11,-3,-2,-3,-23,2,-22,-3,13,1,11,-2,2,-2,-3,-3,-28,1,19,-2,8,-5,24,-1,-6,-2,4,-3,-1,-3,3,2,2,-2,0,3,9,2,-1,-5,-6,-4,2,0,10,4,-1,-2,3,-1,7,1,-1,-4,3,-1,0,4,10,3,1,-1,-3,-4,7,1,16,-6,-5,-1,2,-3,-14,0,17,-2,5,3,11,-3,-13,-9,15,3,11,-1,6,3,16,-8,-5,-2,-11,2,10,-5,-5,-2,-14,2,3,-2,-3,-1,11,-4,-12,0,4,-4,-5,-4,-10,0,-6,4,1,-3,-5,-1,6,-1,0,-7,-5,-6,-6,3,-9,1,2,5,-6,-6,-17,13,19,11,-11,-4,-16,-2,-1,2,4,2,-8,-1,-19,10,-2,-2,-4,0,1,-5,-13,3,14,-8,-3,-2,-10,0,-12,6,-6,-1,11,-2,0,-5,7,-2,-2,-4,8,2,9,-4,-5,-2,10,-6,3,-5,1,4,9,-3,-2,-1,2,-2,5,4,10,-3,4,-2,-6,-3,9,-1,-2,-3,-8,0,9,-5,9,0,-2,-3,4,0,4,-4,-3,0,1,-9,-3,0,-11,10,3,-10,8,-7,-10,1,1,-6,-22,9,-1,-2,-3,1,-5,4,0,-3,-1,0,-24,13,3,-7,-15,7,-7,0,14,-12,9,-1,-1,-2,22,-8,13,-8,-3,-2,2,-4,-6,-1,-22,6,-24,3,-10,2,-9,7,-13,0,-17,5,3,2,-8,-1,-13,7,12,4,-18,3,2,3,-6,-2,-19,12,4,4,-13,0,-3,-3,-2,3,-6,1,-5,4,-4,-2,5,-4,-1,-1,-20,0,-1,-2,-22,-3,-24,5,-3,3,2,6,15,5,-2,3,2,2,30,-4,7,-4,-2,-3,3,-1,2,3,-9,6,45,4,-4,5,-13,8,27,12,5,6,12,4,-23,20,1,2,-10,0,0,7,-6,0,2,-3,-5,0,-13,5,3,2,-4,1,5,2,-38,-7,1,6,18,3,-3,3,-14,4,5,3,-17,0,5,3,-15,1,-3,8,-11,0,-15,7,-7,-4,9,-2,3,-6,-14,-2,-41,4,13,-5,1,-2,-1,0,-13,4,-15,-2,-17,3,-53,1,-10,2,-4,4,2,2,-29,-4,-20,5,-12,11,32,-2,14,1,-54,10,-3,9,7,4,-4,2,0,3,10,8,2,6,31,12,26,3,28,-1,1,-2,-23,-9,-11,-10,7,-6,2,-11,24,-11,-32,-7],[-1390,1660,62,-1,-41,-6,69,5,10,-2,17,0,4,-1,-4,-1,11,-3,-3,-2,31,1,8,-2,2,-1,-1,-1,-47,-9,-60,-5,-6,-2,-36,-4,59,4,18,-1,-76,-15,-18,-6,-23,3,9,-6,-36,-3,30,0,-16,-4,5,-1,-6,-2,-21,-1,-39,3,19,-2,5,-3,-3,-2,-43,-2,-28,2,26,-5,22,0,-1,-4,-81,1,14,-3,33,1,36,-6,-9,-3,-30,-1,24,-3,-15,-7,-41,-1,-2,-9,-8,-3,-41,-1,-22,5,7,-4,-15,-1,4,-2,47,0,3,-1,3,-4,18,1,6,-3,0,-2,-6,-4,-48,-7,-6,0,3,3,-2,2,-15,1,-17,4,6,-5,-33,0,-6,4,-2,-6,-17,-1,-26,6,-5,-4,-13,1,-3,3,0,-4,-18,0,-2,7,-2,-2,1,-5,-20,2,1,7,22,5,32,2,-20,6,-6,4,7,3,27,-1,16,-7,17,-2,23,2,19,9,1,2,-2,-1,-22,-8,-21,-1,-9,1,0,4,-5,4,19,5,8,0,-14,1,2,6,-16,-9,-12,0,6,5,-20,-4,-13,1,1,4,14,7,36,3,35,-3,30,5,-53,0,-3,1,3,1,16,-1,-33,12,-23,4,-4,5,2,3,56,0,40,-11,24,-2,8,1,-18,1,-40,12,123,11,-37,2,8,4,28,6,-46,-7,-11,-5,-25,-4,-38,-1,14,3,-6,0,-53,-5,-28,2,-1,1,3,2,24,5,39,3,-50,-2,-38,-8,-27,4,-4,1,2,1,53,2,31,5,-93,-5,-7,2,15,2,-10,2,42,4,-18,0,-36,-3,-5,1,15,4,-38,0,15,4,58,5,21,-3,7,2,32,-1,-31,4,34,5,26,-2,19,-5,6,0,-8,2,4,1,62,-8,-60,11,15,2,-8,3,26,-1,-8,3,4,1,45,-2,-22,2,-6,2,5,1,48,-1,30,-7,7,2,-30,7,55,0,35,-6,-16,4,13,4,16,0,21,-4,-9,2,6,2,32,-2],[-1886,1435,10,0,1,-2,14,-6,3,-6,-2,-4,13,-4,6,-7,6,1,4,-3,-15,1,-4,-3,10,-1,-18,-8,12,0,8,-2,14,2,-5,-2,21,-2,-10,-4,-7,1,15,-8,-2,-8,7,-5,7,5,5,10,7,5,5,0,20,-9,5,-9,-2,-2,-9,1,1,-7,19,-15,16,6,3,6,9,5,5,12,17,2,-5,2,5,4,-11,4,-2,12,63,-4,-8,-3,9,-2,1,-3,17,-1,1,-2,-12,-4,11,-1,3,-2,-13,-6,-13,0,7,-6,4,1,-1,-5,15,-9,-3,-9,-39,-14,-23,12,-6,2,-5,-3,7,1,11,-5,7,-8,0,-2,-9,2,-7,-2,-19,7,-22,-1,0,-3,15,-5,-23,-13,-7,-2,-10,0,-36,12,-33,0,7,-2,1,1,22,-2,19,-9,38,-3,-5,-7,-16,-13,-14,-4,-8,2,1,-3,-9,2,-4,3,-5,-1,4,-4,-6,1,3,-4,-3,-2,-13,-2,-35,5,-23,6,3,-6,6,0,-3,2,24,-5,-5,-3,12,3,23,-8,-2,-7,-13,-3,-18,0,8,-4,-12,-1,-4,-4,4,-4,-13,4,6,-3,-9,-3,0,-2,-5,0,6,-4,-12,-5,0,-3,-4,-1,1,-3,-9,-11,-5,-2,2,-2,-3,-9,0,-14,-3,-4,13,-7,-1,-8,5,9,18,0,15,-29,-7,-8,34,7,10,-1,35,-8,15,-7,12,-9,36,-8,10,-5,-3,-5,6,4,23,0,30,-5,4,-5,-4,-11,5,-9,0,-11,-3,-4,14,-12,-5,-5,8,0,16,-9,4,-7,-8,-6,7,4,8,0,15,-11,-7,7,0,5,8,5,8,-8,3,6,-5,6,11,9,-6,8,1,4,-8,16,3,4,-3,2,2,1,-5,2,2,1,-11,10,38,13,21,14,4,7,0,17,-7,11,-5,5,-27,14,1,4,14,10,-2,2,2,4,8,-2,-3,2,4,6,-6,2,3,1,-5,6,4,2,-6,2,4,3,-12,0,9,8,0,5,5,2,-10,6,-3,9,16,5,31,-5,3,-1,-3,-1,9,2,14,-4,0,2,19,5,20,-6,-1,-6,5,1,5,-1,4,-3,-3,-2,7,2,4,-2,-4,-3,4,-1,-2,-1,7,-4,22,-2,6,-4,11,3,1,-3,-7,-7,2,-8,-20,-1,18,-3,3,-4,-2,-7,7,-1,-4,-9,-2,-1,-3,3,-7,-4,7,-1,11,4,11,0,6,-3,3,-5,-2,-7,-14,-5,13,3,8,9,2,-4,-3,-3,6,5,1,-8,3,4,17,6,7,6,5,-3,2,-4,2,2,-3,5,7,4,6,1,-6,3,6,2,-2,3,9,-1,-7,3,-1,5,8,-1,-2,3,7,9,6,-2,2,-2,-7,-3,9,1,2,-2,-1,-4,4,1,6,-6,-4,-2,3,-2,5,1,3,-3,-11,-3,14,0,-1,-4,5,1,4,-5,-14,-6,19,3,-4,-6,-9,-4,15,3,4,-4,7,-1,0,-6,-11,-2,12,-2,1,-1,-3,-2,13,-5,0,-6,-23,2,15,-5,-4,-3,10,-1,-5,-2,7,-1,1,-3,-3,-1,7,-3,7,2,4,-4,4,1,-1,-3,4,-3,-8,-9,17,5,6,-2,-8,-8,12,8,5,-1,4,-6,8,-2,9,3,11,-6,-6,-4,-15,-3,-4,-4,-23,-4,-7,-5,-5,1,6,-3,-5,-5,34,15,14,2,-7,0,0,2,18,-1,5,-7,-7,-4,3,-3,10,6,6,0,12,-6,3,-5,-2,-4,2,-7,-10,-2,11,-2,-1,-2,-4,1,7,-4,-27,-15,-30,-3,-32,-21,-32,-3,-4,3,-16,1,-51,0,-25,-2,-9,-4,-8,-13,-19,-3,-27,-20,-27,5,23,-6,2,-1,-5,-7,-25,-19,-19,-5,-16,-7,-9,-9,-12,-5,-5,1,6,-4,-14,-7,23,8,8,12,21,11,32,10,21,18,24,14,33,10,22,2,13,-1,12,-6,1,-2,-6,1,5,-3,-2,-6,-18,-8,-14,4,-15,-4,7,1,10,-3,5,-5,12,4,6,-2,-4,-8,-8,-5,9,-1,-1,-3,7,-13,13,-2,1,-1,-4,-2,7,-3,20,-2,-1,-2,5,-1,11,5,4,-4,5,1,3,-3,1,-2,-3,-2,8,-1,-45,-13,-6,1,0,-4,-8,3,-2,-3,-4,1,0,-4,-24,-17,-5,1,-3,5,-5,0,-1,7,7,8,-5,-1,33,17,6,-7,1,4,15,3,-30,0,11,10,-4,-1,-3,3,1,-3,-4,-3,-22,-9,-4,2,1,2,-8,-6,-13,1,0,-5,2,-1,-4,-4,-13,-1,-4,-4,-2,2,-6,0,-2,-5,-5,2,2,2,-1,2,-10,-11,-5,-2,-1,2,-1,-2,-1,2,-3,-5,-3,2,-5,-2,-13,-18,5,-5,-9,-5,6,-2,6,-10,9,2,-5,4,3,1,3,-8,-14,-3,-1,3,-9,-4,0,5,-2,-1,-3,2,-2,-8,-28,-2,-22,-11,3,6,-2,4,0,-7,-6,-7,6,-3,-3,-12,0,4,-7,-12,-9,-9,0,4,-12,7,2,6,7,4,-8,-4,-2,-6,9,-14,-2,-4,3,-3,-18,-26,0,5,6,11,-4,0,0,8,-4,-1,-4,3,0,3,5,0,-7,2,4,3,-4,1,4,4,-2,2,4,3,3,1,-2,0,3,2,-4,1,-7,-6,-3,0,2,-2,-2,-2,3,-14,-5,4,6,-9,-10,6,-1,-2,-2,3,-5,-1,4,10,-5,-10,21,-10,-2,-4,-3,0,-12,9,16,-12,1,-4,-3,1,-1,-3,-6,5,9,-9,-2,-1,-5,4,-12,3,12,-4,3,-5,10,0,9,-22,-8,17,-1,-4,4,-7,-7,4,0,-3,-8,-3,-4,5,0,-6,14,0,-1,-5,5,5,2,-2,-1,-4,-7,-6,-7,1,-2,3,-3,-2,-6,2,11,-6,-6,-5,-5,3,2,-3,10,0,2,-1,-2,-2,-17,-5,-2,3,0,-4,-7,-5,-4,-7,0,4,-1,-5,-8,0,-9,-4,-7,-9,-1,3,0,-5,-14,-7,0,-3,-14,-3,4,-2,-3,-2,-4,3,2,-5,-8,-6,-3,-7,1,0,-4,-4,2,-2,-3,-1,-1,-8,5,-20,15,-26,-2,-5,3,-7,-3,6,0,6,-2,-3,0,5,-3,3,2,-7,14,-32,-2,-19,-7,-12,-12,-2,-1,3,4,-1,-8,12,-9,6,-3,7,2,4,-4,-3,1,8,-6,-2,-8,13,6,7,-5,3,0,-6,-4,3,4,21,-21,21,-7,3,-5,-1,-2,-3,-18,-4,-1,4,-7,4,2,4,-4,-3,-13,5,6,0,-2,2,-19,-3,4,2,0,2,-3,0,-3,-4,-14,-2,4,1,-4,8,-3,-7,-15,1,-14,-5,-11,4,-4,-1,-1,-3,4,-2,9,2,2,-1,-3,-2,3,-2,5,3,1,-5,-7,-4,14,-8,-3,-4,-5,0,-2,5,-13,6,2,-2,-2,-6,-7,3,-5,-3,-11,3,3,0,-2,5,-5,0,-8,6,-7,-6,-18,5,-14,-2,0,6,-1,-6,-17,-6,4,3,-5,0,1,4,-5,-1,2,-7,-7,-8,-12,-6,-8,-3,5,3,-9,-1,-4,2,5,-5,-6,-2,-1,1,-2,-4,-6,-1,2,-1,0,-2,-8,-3,3,-4,-3,-6,-6,2,1,-3,4,-1,-1,-6,2,-9,6,-9,-10,-33,-4,-36,2,-10,9,-11,-2,-6,0,6,-7,10,2,-9,11,-20,13,-15,3,-10,10,-11,-2,0,5,-2,-1,2,10,-2,15,-11,18,6,13,0,9,4,9,1,2,-3,7,-2,6,3,-2,6,-2,0,14,9,1,8,4,4,3,21,11,6,27,5,9,1,15,-3,1,2,-3,0,6,1,5,-4,0,-8,-12,-15,-1,-8,-5,-4,5,-1,-4,-5,0,-2,3,1,-7,-21,-4,5,0,7,-6,-10,4,0,1,-2,-3,-13,-1,-19,-12,-15,6,-3,0,4,9,-5,9,4,16,-3,11,1,8,3,-1,1,10,-2,11,2,8,-4,6,0,10,-7,-7,1,0,-2,7,-4,5,0,-3,3,6,-2,4,-5,-3,-4,-1,2,-1,-1,4,-10,-6,-12,0,-27,-3,1,1,5,-3,-4,1,-10,-1,1,-2,-4,4,-4,-4,-7,10,-20,11,-13,9,-4,0,-5,3,0,-1,-3,3,-2,6,0,-2,4,7,-6,10,-1,18,8,11,8,10,-1,12,-3,13,-7,21,-22,1,7,-3,5,12,9,5,7,8,2,2,15,-3,-1,5,9,12,10,10,-2,-3,-3,2,-2,5,11,17,0,20,12,3,6,11,5,7,-2,2,-6,-5,-6,-11,-4,6,-11,-2,0,3,-7,-10,-17,10,-15,7,2,3,4,1,7,-9,17,1,8,24,8,3,3,6,-1,0,4,-8,-1,-2,6,2,4,4,2,7,-14,16,-1,9,-6,5,-13,38,3,8,-8,14,-4,19,8,9,1,-11,3,48,2,-10,-4,-10,0,4,-5,-1,-5,4,3,5,-8,4,4,7,-7,0,3,3,2,16,-11,-4,-4,-5,-11,-7,0,6,-4,10,4,13,0,27,-17,6,-8,-3,-19,5,9,8,-1,15,-12,1,-13,5,9,14,-2,7,-4,1,5,30,-1,6,-2,-2,-9,6,9,19,-7,12,-10,0,-4,2,2,3,-3,1,-7,3,6,4,-12,2,5,7,-4,10,-39,5,-6,10,-4,1,-10,-17,-19,-11,-6,-14,-25,-13,-4,14,-1,21,13,4,-16,6,-5,8,3,6,-2,8,4,-7,-18,9,15,10,8,5,-2,2,2,-2,2,0,5,7,8,11,2,3,-2,0,2,39,-14,2,-7,5,5,8,-6,-2,-1,3,1,2,-6,-4,-4,2,-2,4,4,1,-4,-4,-4,-2,-13,5,5,4,10,3,-1,-2,-6,16,8,23,-8,7,1,8,-3,21,2,10,-1,29,-17,26,-24,12,-4,12,1,10,-2,5,-8,8,-29,0,-19,-10,-26,-8,-9,-3,0,0,-3,-10,-13,-11,-6,-7,-12,-1,3,-7,-17,-11,-15,-5,-2,-4,7,-3,-4,2,-2,-7,-14,2,0,-1,-9,2,0,-2,-12,3,-24,-6,-27,1,-10,-10,-11,-3,-26,-4,-4,-8,-16,-8,-7,-3,-7,-1,-15,-14,-6,-6,-6,-1,-7,-18,0,-4,4,-1,-5,-14,-2,4,2,-3,2,-16,-3,2,-4,-16,-7,-2,-4,-10,0,-18,-9,-23,-16,1,-2,-5,-5,0,2,-4,1,-2,-4,-5,2,7,-5,-5,-5,1,-7,-3,-1,4,-19,-1,-18,-4,-10,-19,-15,-11,-22,-12,-16,-23,-17,0,5,7,1,9,6,2,8,3,0,1,4,5,4,0,5,2,0,1,4,-10,-2,-5,6,3,-6,-3,-8,-1,2,-3,-9,-9,-6,-5,-10,1,-5,-10,-20,-15,-13,-8,-12,-7,-5,-15,-6,-15,4,-11,-3,-19,9,-14,-1,-11,12,-1,4,2,10,5,5,-2,10,1,-10,-5,-3,-3,-11,3,-11,-2,-2,4,-8,15,-6,8,-7,-5,-11,6,-8,8,-2,-1,-11,-16,-23,-13,-7,-33,-8,-25,-3,-15,1,-10,3,1,-9,5,-2,-3,-1,2,-1,-1,-8,-3,-1,-2,-6,3,-9,-3,-5,-11,-4,-13,-1,-25,8,-6,-3,3,-24,9,-3,0,-3,3,-1,6,1,1,3,-4,1,9,2,3,-4,1,-8,-9,-4,-9,8,-9,-3,-2,-2,15,-4,-11,-5,-8,-7,-1,-16,-7,-6,0,-7,-11,1,-15,-6,-13,-16,2,-8,14,-11,19,-3,2,-8,-9,-6,8,-2,-33,-20,-5,-6,-2,-12,-2,-3,-7,-2,-8,7,0,-4,-7,-1,8,0,4,-3,-11,-5,-4,-9,-4,-4,3,1,3,-11,-8,-1,10,-2,11,-12,-17,2,-7,-5,-24,-6,-4,-21,-6,-2,-18,5,-4,6,9,2,2,-3,-1,-2,2,0,1,5,9,4,3,3,-2,2,-3,1,-18,-8,-5,-6,-10,4,6,10,6,-1,7,3,12,1,-24,1,-8,-10,-11,4,8,3,3,4,-10,-4,-8,1,-1,5,-4,6,8,-3,3,3,9,-1,9,4,5,-5,-3,-3,4,2,-3,5,3,3,-1,3,-12,5,11,-7,-18,-5,-5,5,-9,2,5,2,0,7,-17,4,-6,7,8,1,-1,4,2,2,6,-3,4,-6,7,-3,4,6,-1,3,-7,-7,-4,5,0,2,5,0,-14,6,6,4,8,0,-7,4,0,4,9,0,-5,3,3,9,-5,-10,-3,2,0,16,7,2,-10,1,-2,9,24,-3,-4,3,-2,7,-5,-6,-6,0,-8,5,2,3,6,-3,2,2,-7,3,7,5,0,5,-3,3,-3,1,-1,-3,-10,3,0,5,-11,-4,2,-5,-5,5,15,11,-2,5,18,3,1,5,3,2,3,-1,-4,-12,-8,-3,9,1,1,6,3,1,1,-5,-5,-10,2,0,5,13,-4,5,1,3,10,3,6,-2,-10,4,1,3,1,2,12,5,1,3,1,3,-12,6,1,5,3,1,1,4,-2,7,7,5,-2,8,2,3,2,0,-2,5,2,1,5,-4,-2,8,-6,2,9,5,1,3,-5,-4,-8,4,-6,-6,-5,0,-5,1,3,3,-4,2,-3,8,6,23,5,3,3,12,-5,14,1,9,-4,7,0,7,1,3,8,1,2,9,10,19,-1,3,9,10,4,19,7,10,-2,11,6,9,-5,38,1,8,5,4,2,10,-4,14,6,11,11,41,-1,11,5,11,-2,12,3,22,-4,6,1,4,4,4,5,27,-1,36,-4,26,-20,14,-4,8,-18,12,-26,10,-27,16,-17,15,-9,16,3,1,0,9,-12,20,-6,6,-1,8,-9,7,-22,54,-25,37,-23,14,0,3,4,1,1,4,-9,20,2,8,9,10,17,12,4,11,-2,11,-2,-10,-2,0,1,4,-6,-7,-13,10,4,2,-3,20,7,5,2,5,3,0,-4,5,9,10,-1,13,24,8,1,5,-4,3,5,5,4,-2,0,12,11,3,5,4,14,24,-3,0,-1,3,-1,-2,-1,6,-2,-1,4,10,-1,12,-4,5,6,5,-4,8,2,7,-16,20,-5,10,2,1,3,6,8,-5,-7,7,-2,-2,-4,2,0,-3,-2,6,-9,6,-10,1,-5,-3,-1,-5,-14,-8,9,-14,-17,-6,-4,14,-4,-5,-5,1,-5,9,-19,3,-3,-1,-1,-4,-8,12,-3,1,3,-6,-6,2,-3,2,3,4,-3,7,-17,8,-2,7,-11,7,7,-9,-4,-4,-11,6,-4,8,4,9,-5,3,3,4,-22,23,-16,13,1,3,5,-2,-3,8,-6,1,-4,-5,-14,3,4,-2,-26,7,-14,7,-18,2,-17,11,-33,30,-9,5,7,-6,-13,4,1,3,-4,-1,-2,2,-2,-2,4,-2,-34,-11,-14,5,-11,1,-15,7,-5,5,-19,3,-23,10,-21,15,-16,2,-15,6,-9,10,-21,9,-11,14,-3,8,8,4,-2,3,-3,1,5,6,1,8,-5,2,-4,8,-3,13,-23,25,-16,11,4,-2,1,3,-9,2,-7,10,5,-1,-13,7,-2,3,-5,-1,3,5,-8,-2,-2,8,4,5,2,-1,-4,6,-4,3,-5,0,-4,8,-11,4,-2,7,1,4,-11,2,-12,10,-9,11,-12,20,-7,16,1,8,-11,3,-3,4,-4,2,-4,-3,-16,8,3,-5,-2,-10,5,-13,0,-7,18,-16,5,-8,6,-3,2,-6,5,-2,2,-11,8,-7,10,-16,3,-2,-2,6,5,-4,5,-18,12,-19,1,-10,6,-5,2,5,17,-17,-2,-7,-10,-5,-7,14,-29,19,-5,6,0,14,-7,13,-12,8,-3,7,-2,-3,-7,-2,-5,5,-12,5,-2,5,-9,6,-1,2,15,0,5,-3,-4,5,4,10,-18,18,-14,8,-8,21,-5,3,-1,5,-6,7,-1,4,2,2,-9,10,-8,19,-13,8,-6,1,-2,5,-13,2,-9,6,-18,1,-3,3,0,10,-25,25,2,10,-12,7,-2,7,1,5,8,-6,-7,9,2,1,16,1,-18,2,-2,-6,-9,4,-1,-1,2,4,-16,14,-3,18,-10,11,6,22,-10,27,8,18,4,38,-1,12,16,-1,-17,3,0,6,2,-3,1,4,-4,4,5,2,-5,2,-1,-2,-5,14,-5,6,-1,9,14,-5,24,0,3,-5,-10,-11,5,1,-3,2,10,8,-3,-6,2,-6,-3,-2,-2,3,-4,-4,8,0,6,4,-1,9,3,4,-5,3,2,3,-5,3,3,1,-1,5,-6,6,-5,-1,0,3,-2,0,-1,2,7,3,-8,-1,2,7,-7,-6,-8,3,-1,4,4,-3,4,2,-6,1,0,5,2,2,-2,1,-1,-5,-4,-2,-5,0,-6,3,-7,9,4,5,0,4,-4,-7,-9,0,-1,3,-2,-4,-9,1,-7,2,11,2,-12,0,3,3,-3,0,0,4,-3,-3,-8,-1,-13,6,0,4,6,5,14,2,-13,0,-6,-4,-4,3,2,7,-2,0,1,4,7,3,4,1,11,-7,-10,8,5,5,-1,3,-1,-4,-16,-8,-5,-9,-5,7,6,3,2,5,-6,-4,4,11,-6,-1,-3,6,-12,4,-1,4,6,3,-1,-3,19,-5,-5,4,-9,1,-2,4,4,2,-8,0,-5,-4,-1,-5,-6,-3,-16,9,6,9,9,2,-10,-1,-7,4,2,5,16,16,-5,2,-5,-10,1,17,-3,-5,2,-7,-3,-7,-7,-4,-6,1,-4,7,6,3,-8,14,2,2,-15,-4,-3,-7,-3,0,-2,4,7,8,6,1,-13,4,-6,7,-6,3,-1,3,-12,2,0,4,-4,6,11,-2,-9,6,7,1,-10,-1,-7,4,0,5,3,4,-6,-5,-9,3,-10,9,-4,11,-3,-2,2,-2,-2,0,8,-19,-16,3,1,4,-4,4,4,2,-3,-1,-3,4,1,-5,-3,-1,-15,5,1,-1,-2,-2,9,-1,4,-2,-2,-2,9,-3,-11,-4,-19,7,-19,11,-25,8,5,3,0,5,3,-1,1,-6,2,4,4,1,-9,3,-19,-6,-20,4,2,2,-2,2,-5,-3,-26,3,-24,-2,-1,3,-14,4,4,6,-11,-5,-13,2,5,3,-18,2,3,1,-5,2,1,3,6,1,-32,-4,-2,1,5,5,-12,-3,3,0,-3,-4,-4,0,6,-3,-8,-4,11,1,3,-1,-5,-2,0,-5,-5,-3,-16,0,-3,2,-4,-7,-2,3,-2,-3,-4,1,1,-2,-5,-3,-8,0,-7,-6,-16,-1,-4,1,1,3,10,2,7,5,-8,-2,-8,3,9,9,1,9,18,6,27,-2,-19,5,14,7,-6,0,-7,-4,-12,0,-20,-6,-4,-3,1,-2,-16,-10,-9,1,7,-3,0,-3,-11,-3,3,-1,-1,-2,-11,-1,-9,-6,-2,-4,16,-4,1,-1,-2,-3,-17,-9,1,-3,-15,-3,-16,-9,-13,-4,1,-3,-5,-4,-35,-11,-3,-3,5,-2,-4,-2,-2,2,-4,-4,-14,-4,-3,-3,-2,4,-29,-9,-5,0,1,3,4,0,-6,1,-12,-9,-6,-2,-5,4,0,-5,-9,1,-1,-3,-4,-1,1,5,8,2,24,14,10,2,6,0,-2,-2,4,-3,2,2,8,-1,-5,4,5,6,28,12,5,-2,0,5,7,5,9,5,8,-1,-5,4,2,7,8,3,-6,1,0,3,11,7,3,8,-7,-5,-21,-6,-6,5,2,3,6,0,-6,2,-6,-3,-2,0,0,-10,-3,-1,-14,10,-5,-2,-9,5,-18,-5,-2,-3,-16,0,9,3,-2,4,3,2,-7,1,-1,3,4,6,-11,14,9,8,-4,0,-11,-9,3,-1,0,-4,-27,-4,-15,10,-8,2,0,2,-6,1,11,7,10,-3,-1,-3,7,3,5,-3,7,3,-10,2,6,1,-30,1,5,3,-9,1,1,2,-3,-3,-3,0,-6,5,0,4,-5,-1,-1,3,7,1,-6,2,10,1,-2,5,10,7,9,1,-2,2,5,2,-4,-2,0,6,8,3,-2,2,2,1,9,1,7,-2,-3,-3,9,1,14,4,6,6,16,-2,11,4,3,3,-4,9,-10,4,11,3,1,4,-5,3,-12,-3,-19,-8,-10,5,-2,-1,5,-2,-2,-2,-11,4,-26,-3,-23,3,-7,3,2,4,-11,4,16,3,-25,2,-14,5,34,10,15,0,-4,2,1,1,27,6,16,-1,-5,1,3,-1,-6,-7,7,-2,35,-1,10,5,8,-2,-1,3,-16,1,-6,6,-7,2,-1,2,5,1,7,-3,-1,-3,3,-2,6,-2,27,-1,-2,4,-10,1,-11,-2,-9,3,-1,2,6,4,-2,0,-37,2,-11,10,-54,15,8,2,4,9,47,3,14,7,4,7,21,12,3,-2,-7,-2,22,3,18,6,3,-1,-3,-4,5,-1,1,4,8,0,-14,3,8,3,36,1,29,11,-2,-1,2,-1,17,-4,-11,-3,4,-2,16,5,10,-2,-3,-2,12,-2,19,3,19,-2,-3,-4,14,-2,-4,-2,54,1,31,-6,38,-1,24,-3,28,2,36,-9,44,-3,39,-11,40,-5,-4,3,-9,2,6,2,-6,1,4,4,8,0,3,3,14,1,1,4,10,-4,-6,-5,21,4,5,4,10,0,-3,2,28,3,10,5,14,-1,5,2,3,-2,-26,-9,-22,-2,-15,-6,-14,-8,5,-2,-4,2,15,0,-3,1,1,4,16,4,2,3,10,-2,5,2,2,-5,17,10,24,5,-5,-3,2,-2,4,1,11,7,12,3,-9,3,3,3,15,-5,20,-15,15,-4,7,2,-4,4,3,4,9,3,-5,1,9,2,2,-1,1,-7,6,-1,-8,-5,3,-2,16,1,7,3,3,5,20,0,96,-18,24,-1,-4,2,9,1,16,-3,21,-9,-3,-3,-13,0,-8,-2,-6,-5,6,-2,54,-2,29,2,19,4,8,-5,12,-1,4,-6,5,4,12,-7,2,-2,-2,-1,-10,0,25,-14,-9,7,-1,4,12,-1,-16,18,4,2,-1,3,27,3,1,2,13,6,-14,-2,-3,-3,-20,0,-3,-4,-10,0,-9,3,8,6,43,6,9,-1,6,-9,15,-3,3,-4,21,1,23,-7,15,-1,22,3,31,-2,10,1,-6,3,1,2,14,-7,10,-2,6,3,-1,2,-11,3,-9,-2,-9,9,17,1,-3,2,2,1,10,-1,7,-5,11,1,-5,-5,15,4,-8,-15,4,-5,9,1,-2,-2,5,0,3,-4,-20,1,12,-9,-5,7,13,0,3,6,-8,10,4,5,14,1,26,11,-4,1,-1,5,-3,2,-4,-4,-11,0,10,6,-3,1,0,3,13,2,-3,-3,6,2,-4,3,-12,-1,-8,4,-3,-1,-25,5,-9,5,-1,5,6,4,7,0,-2,1,2,2,-9,0,-4,2,0,7,10,5,10,-1,3,3,-9,1,13,7,12,2,6,-5],[-1615,1055,-26,6,4,3,14,0,8,-6,0,-3],[-1472,1356,-18,0,-5,4,7,2,18,-2,2,-4,-4,0],[-1558,1269,7,-4,-8,-3,-12,6,13,1],[-1640,1259,-2,-6,-18,-9,-14,-1,-4,6,10,9,28,1],[-1591,1248,6,-4,-8,-11,-3,-1,-9,4,1,8,5,4,8,0],[-2091,1543,-13,1,-17,10,15,-1,16,-7,-1,-3],[-1910,1556,41,-1,6,-2,-8,-4,-49,1,-5,2,1,2,14,2],[-1976,1600,0,-4,-3,-2,-21,4,-3,2,8,3,15,-1,4,-2],[-1797,1545,-23,2,-3,1,-1,3,7,2,14,-1,9,-3,-3,-4],[-1871,1501,2,-4,-2,-4,-20,0,-41,8,13,8,21,4,20,-5,8,-5,-1,-2],[-2196,1573,9,-3,-3,-4,-76,1,48,8,22,-2],[-2367,1512,-21,0,35,10,3,0,-3,-3,-14,-7],[-2106,1458,-33,12,7,4,22,1,17,-3,2,-1,-1,-5,-14,-8],[-2000,1479,17,-4,30,3,11,-2,2,-3,-13,-3,8,-2,-11,-2,-13,-7,16,2,11,-6,-1,-2,12,1,2,-5,-7,-3,4,-2,-3,-3,3,-4,-20,-4,-12,0,-2,4,-3,-2,5,-6,-9,-3,-10,1,-29,16,-22,3,-19,8,2,6,7,2,6,-1,13,-7,15,1,2,5,5,-2,-2,4,-6,2,15,0,-11,3,-11,-1,-12,4,10,2,10,-3,-9,7,19,0,-5,2,5,1],[-1698,1305,8,4,8,-5,41,-11,7,-9,-4,-4,21,2,6,-3,-2,-1,8,-2,-16,-7,-27,5,-1,5,-17,4,-27,-17,-15,-4,-7,12,-28,-2,4,6,14,5,-2,8,5,20,6,6,5,1,6,-2,3,-4,-3,-2,7,-5],[-1513,1366,12,-3,-2,-12,-5,-4,-31,-2,-7,9,12,11,21,1],[-1591,1473,25,0,22,-3,22,-12,-74,-1,-8,8,-12,2,-1,7,26,-1],[-1954,1529,-1,-2,4,-5,-1,-5,-6,-2,10,-2,1,-5,-6,2,-5,-2,1,-3,4,-2,-8,1,1,-3,-46,0,-4,3,7,1,-11,3,30,6,-67,-4,-5,2,13,5,24,-1,-7,0,-4,2,1,2,-7,1,5,4,-12,1,7,3,9,-1,30,-10,3,1,-8,3,11,1,-17,2,8,1,-16,3,-1,1,21,3,18,-4,-2,3,6,2,20,-5],[-2069,1586,11,-1,5,-3,-2,-3,3,-1,4,2,14,2,13,-3,-2,-3,23,-1,8,-4,-5,-2,2,-3,15,-6,-3,-3,-16,-1,-13,2,-9,6,-31,1,-3,2,-24,-2,-16,2,-5,2,2,2,27,0,-9,2,13,2,-17,1,6,2,-5,2,-15,-4,-1,1,4,4,-16,0,2,5,40,0],[-1838,1623,25,-11,28,-2,2,-1,-1,-4,7,-2,13,-1,-8,3,-1,2,3,1,17,-1,0,-3,-5,-2,14,-1,4,-3,-6,-6,19,1,7,-3,7,2,12,-6,-38,-7,-13,-5,-6,1,-1,3,2,3,-4,-1,-4,-7,5,-2,-15,1,3,-4,-4,-4,-25,8,11,-9,-16,4,-7,-1,6,-2,-5,-1,-42,5,-3,1,3,1,17,1,-28,1,-7,3,9,1,-20,4,57,7,-30,2,-23,-3,-3,2,-20,-2,-13,2,2,3,25,4,-29,-2,-12,4,-6,6,42,-2,8,3,-23,-1,-20,3,17,1,-12,4,0,3,4,0,40,-3,-31,6,10,4,34,1,-2,2,-16,1,0,2,23,0,23,-4],[-1886,1538,21,-3,1,-2,-7,-4,11,3,34,2,15,-4,-17,-1,42,-3,1,-1,-3,-1,-40,0,42,-8,1,-2,-8,-3,15,-2,2,1,-1,2,4,1,9,-3,9,2,4,-2,6,2,26,-4,-2,2,2,1,40,5,36,1,50,-8,3,-4,-18,-4,20,-3,-19,0,4,-2,-3,-4,-33,-3,-20,2,-3,3,0,2,-8,2,3,-3,-4,-3,-18,-2,-12,2,-2,-2,-6,2,-7,-2,-52,0,-3,1,4,5,-4,1,-6,-3,-2,2,-5,-1,0,-2,-7,-2,-20,1,-8,2,1,2,-5,-3,-8,0,-8,3,-4,5,1,1,-6,3,0,3,7,5,-3,4,-18,10,-43,-2,-16,5,8,2,-25,3,10,1,-7,3,18,2,31,-3],[-1924,1571,26,-3,-9,-4,8,-2,-41,-6,0,2,-13,4,14,1,-22,4,-5,3,5,1,-6,4,19,1,24,-5],[-2209,1562,17,-1,-25,-4,15,-3,-2,-3,-10,-2,-33,-2,-16,4,-3,5,20,4,37,2],[-2311,1547,1,-1,-17,-3,11,-4,-9,-1,6,-4,-21,-3,-5,-5,-15,2,4,8,-2,0,-18,-6,4,-3,-8,-4,-12,4,-3,-5,4,-2,-7,-3,-10,0,-9,7,-7,-4,-24,-1,-5,1,1,3,-6,0,10,5,17,1,49,17,45,1,3,1,-7,1,11,2,19,-4],[-2166,1521,12,-1,-6,-4,16,2,6,-4,4,2,-3,3,3,1,21,-1,3,-5,-9,-11,-22,-4,-28,0,-8,2,-73,-13,-23,1,-12,3,-1,2,29,6,24,0,11,5,-52,-4,-3,1,0,3,8,3,-11,1,-3,-4,-7,1,3,-3,-2,-1,-11,-2,-8,2,-7,-3,-15,4,-22,2,7,4,23,1,19,4,-40,-1,7,2,36,3,-33,1,1,3,8,2,28,-1,-20,2,4,4,12,1,16,-1,8,-5,22,0,17,-5,-4,-2,10,-1,10,-5,39,-1,3,1,0,3,-18,5,8,3,-17,6,19,7,10,1,8,-1,-4,-3,11,-7,-6,-3,2,-1],[-1863,1483,19,-4,22,1,14,-4,-23,-11,2,-2,-13,-8,-42,0,13,-5,-10,-9,-23,0,-1,9,-7,8,-1,16,19,-1,-9,5,4,3,36,2],[-1949,1393,4,0,19,-6,11,-9,10,-1,-27,-8,-17,2,-17,6,-23,1,-2,3,2,2,20,4,-2,4,10,-2,-5,4,2,3,10,1,6,-2,-1,-2],[-2290,1452,18,1,6,6,11,1,30,-6,-13,-7,5,-1,29,7,0,2,-9,5,13,0,25,-9,11,-17,8,-1,10,5,-8,5,-11,20,6,1,-3,2,1,1,31,-3,22,-8,10,-16,10,-8,-2,-11,18,-8,10,-3,1,3,28,-8,2,-2,9,0,4,-7,-3,-3,-9,4,-3,-3,-12,3,-7,-3,0,-3,-17,2,8,-4,-1,-5,19,6,3,-1,-1,-4,5,-1,-1,-4,-21,-4,-44,2,2,4,-23,1,-4,1,-1,4,-5,1,-16,-9,-18,-1,-22,-5,-74,-4,-9,7,-2,7,-56,5,-12,7,-2,5,52,5,39,-1,20,1,-42,8,-77,-1,-13,5,-3,1,3,2,59,9,-53,-2,-6,1,10,4,-17,0,-8,2,1,5,15,5,-6,4,3,2,36,10,38,6,7,0,3,-2,2,-6,-9,-7],[-2395,1482,11,2,2,-4,11,5,21,0,42,-15,-74,-17,-8,-7,-14,-2,-5,-11,-3,-3,-23,-1,-27,-7,-18,12,-26,5,-11,1,4,5,13,7,1,5,7,2,-4,4,20,12,-8,3,-10,9,64,4,39,-6,-4,-3],[-1891,1515,-7,4,8,1,4,-4,-5,-1],[-1588,1039,-5,1,8,2,-3,-3],[-1577,1123,-1,0,2,5,3,1,0,-4,-4,-2],[-1579,1125,-4,-7,-2,0,1,6,-6,-7,-5,-1,4,7,-7,-6,-2,1,10,9,1,4,-2,-7,6,8,6,-4,0,-3],[-1594,1150,-3,0,2,2,1,-2],[-1600,1124,-1,2,9,3,-8,-5],[-1601,1195,-2,0,1,2,4,0,-3,-2],[-1936,1459,-6,1,1,3,4,1,5,-3,-4,-2],[-1947,1491,-8,-1,7,3,1,-2],[-1965,1477,-23,1,32,4,3,0,-2,-2,-10,-3],[-1804,1388,-3,-3,-3,2,6,1],[-1810,1384,-5,3,3,0,2,-3],[-1498,1367,-10,5,2,2,6,-1,4,-4,-2,-2],[-1580,1364,-3,1,0,2,6,-1,-3,-2],[-1534,1268,-13,4,4,2,10,-4,-1,-2],[-1296,1251,8,-1,-9,-2,-2,1,3,2],[-1254,1341,-3,0,5,3,4,0,-6,-3],[-1365,1205,-2,1,4,5,7,-2,-9,-4],[-1407,1251,-8,1,-9,5,15,-2,2,-4],[-1297,1227,-12,6,13,0,3,-1,-4,-5],[-1358,1391,-6,1,7,2,2,-1,-3,-2],[-1589,1396,2,-2,-4,-1,-10,0,1,-3,-16,4,8,2,19,0],[-1561,1394,0,-2,-16,-2,16,4],[-1584,1377,-4,2,15,8,8,-1,-11,-7,-8,-2],[-1540,1383,-6,1,-1,4,13,0,-6,-5],[-1301,1238,4,-3,-6,1,-1,3,3,-1],[-1738,1402,7,0,-4,-2,-11,2,8,0],[-1674,1316,9,-2,-2,-1,-15,2,-1,3,-6,4,13,-3,2,-3],[-1732,1355,-6,2,1,3,-2,2,5,4,6,-2,0,-6,-4,-3],[-1693,1311,-9,4,-1,5,8,-3,3,-4,-1,-2],[-2045,1520,5,-1,-12,-3,-14,-1,5,3,-14,0,-5,1,4,2,-12,1,33,4,10,-6],[-2025,1532,-7,0,13,3,14,0,-20,-3],[-2080,1532,19,-3,-26,-2,-5,5,10,1,3,0,-1,-1],[-2060,1563,-5,0,7,2,2,-1,-4,-1],[-2034,1554,-14,1,-1,2,25,0,4,-2,-14,-1],[-1795,1530,-8,0,-8,5,12,2,5,-2,-2,-2,1,-3],[-1922,1510,-15,-3,-3,2,13,4,8,-2,-3,-1],[-1906,1490,-11,2,7,1,4,-3],[-2277,1555,-15,0,-9,4,14,3,15,-5,-5,-2],[-2421,1515,-3,1,6,3,-3,-4],[-2271,1535,-26,1,19,2,8,-1,-1,-2],[-2082,1501,-16,2,9,5,7,0,9,-5,-9,-2],[-1109,1031,-3,-3,-9,-1,1,-3,4,-1,0,-2,-18,-20,-2,-9,12,10,1,-3,13,1,-13,-8,6,1,-5,-4,14,1,1,-3,2,3,-2,-8,17,9,1,-4,10,2,7,-3,1,-3,-12,-7,6,0,-2,-2,5,-1,-8,-5,21,5,-2,-5,-14,-8,4,0,-4,-4,4,-3,7,7,9,2,-6,-7,0,-5,4,1,3,4,3,-4,-8,-17,-11,-1,0,10,-8,-6,-4,1,7,11,-3,6,-4,2,-6,-9,1,3,-8,-3,-9,-10,-10,-1,-3,2,1,1,8,3,14,10,-11,0,-5,-4,-11,1,6,2,0,4,-18,-5,-32,4,-12,-3,-6,1,-2,6,20,11,-16,1,6,4,-1,-2,4,-1,6,10,8,-2,-2,2,2,3,-4,0,0,3,4,3,4,-1,-3,4,10,16,5,2,-2,2,5,3,0,3,7,7,13,4,12,0],[-1111,1014,-1,2,3,0,-2,-2],[-1091,992,-5,-2,-1,2,6,0],[-1082,995,2,-2,-6,-1,0,2,4,1],[-1125,937,-3,-1,1,6,2,-5],[-1085,949,-1,0,3,4,-2,-4],[-2004,1376,-8,-1,0,5,5,0,3,-2,0,-2],[-2000,1380,-5,1,2,2,3,-3],[-2006,1410,-8,3,8,-1,0,-2],[-1910,1391,2,-1,-2,-3,-5,0,0,4,-3,-4,-2,1,3,4,7,-1],[-2023,1388,-4,3,6,-1,-2,-2],[-2037,1372,-9,2,9,2,3,-2,-3,-2],[-2091,1368,-10,3,9,0,3,-2,-2,-1],[-2158,1348,-1,-2,-4,3,0,4,3,-1,2,-4],[-2162,1340,6,0,-3,-3,-3,3],[-1220,1121,-4,0,2,2,2,-2],[-1235,1151,2,-3,-7,3,5,0],[-1383,1181,-4,-2,1,4,3,-2],[443,1207,5,-1,-2,-1,1,-2,-5,3,1,1],[429,1211,-3,-1,-2,2,5,-1],[-1288,1207,-7,1,-2,2,9,-3],[2523,695,-3,2,2,1,1,-3],[1450,-148,-1,-1,-2,4,2,-3,0,4,1,-4],[497,1300,-5,1,7,0,-2,-1],[599,1396,-4,0,2,2,4,-1,-2,-1],[99,1222,-3,0,1,2,2,-2],[162,1267,-6,1,5,1,1,-2],[250,1318,-1,1,2,1,5,0,-6,-2],[248,1321,-1,0,2,3,3,0,-4,-3],[395,1404,7,-2,-6,0,-4,3,3,-1],[469,1416,-12,-5,-10,-1,-7,3,29,3],[416,1402,-8,1,8,1,0,-2],[512,1423,11,-2,-11,-2,-6,2,6,2],[472,1411,1,-2,-8,-3,-7,2,13,4,1,-1],[480,1411,-3,0,-4,3,6,0,3,-1,-2,-2],[277,1365,5,0,-1,-1,-16,-4,1,3,11,2],[259,1357,-2,-1,2,4,3,1,-3,-4],[350,1392,10,-2,2,-2,-3,-4,-9,0,-8,-4,-6,1,3,2,1,4,7,1,-2,2,5,2],[385,1401,7,-2,-16,-7,-15,0,13,4,0,2,7,3,2,4,2,-4],[315,1371,8,6,7,-1,0,-3,-10,-5,-35,-4,7,4,10,1,6,3,3,5,-2,1,1,3,9,5,3,-2,-6,-4,3,-5,-4,-4],[304,1379,4,-3,-4,-4,-17,2,14,4,0,2,3,-1],[225,1297,-10,0,5,3,5,-3],[102,1206,0,-2,-3,1,0,4,3,-3],[-1581,1519,-13,-1,14,5,3,-1,-4,-3],[-1433,1547,-17,1,10,1,11,-1,-4,-1],[-897,1642,-38,5,-12,5,19,2,30,-4,3,-2,-2,-6],[-373,1637,-8,0,-11,5,6,0,13,-5],[-352,1597,-21,-3,-10,3,23,4,11,0,1,-2,-4,-2],[-380,1559,-3,0,-3,8,7,1,1,-6,-2,-3],[-372,1521,-2,-1,-8,9,1,5,6,-1,3,-12],[-360,1508,2,-4,10,-3,-30,0,1,5,17,2],[-359,1553,-4,1,9,3,-1,-3,-4,-1],[-599,1671,83,-6,-124,-3,-1,-2,139,3,13,-5,55,-4,4,-2,-2,-1,-30,-4,-130,-4,-6,-2,7,-2,34,2,54,-1,17,-6,16,1,8,5,35,1,4,-2,-2,-7,-36,-13,-3,-2,2,-1,69,17,44,-5,27,8,37,0,36,-2,20,-5,-40,-8,-20,-1,4,-3,-5,-2,-45,-4,16,-2,-11,-4,-31,-2,-28,2,-14,-5,2,-5,14,0,-1,-8,8,-3,-43,-11,4,-2,-16,-17,7,0,11,4,27,-4,4,-2,-3,-1,-14,3,-11,-2,5,-3,23,-5,17,1,3,-2,-1,-5,-5,-3,-38,3,-22,-4,-15,2,-5,-2,14,-3,8,-6,12,1,21,-4,-2,-2,9,-5,2,-5,1,-4,-3,-2,-20,2,-23,-6,-12,2,11,-3,14,2,4,-3,-5,-5,4,0,9,7,8,0,14,-9,1,-4,-38,-5,-16,3,4,5,-5,1,2,-2,-8,-3,2,-2,-3,-3,40,-4,-3,-7,-3,-1,-34,-4,-18,3,-18,7,-11,-3,-16,5,14,-7,-25,-5,-24,4,14,-4,-20,-2,4,-2,46,7,18,0,42,-10,0,-10,-5,-1,0,-5,-35,8,-12,11,-40,-7,37,4,3,-6,-9,-5,11,1,52,-13,-10,-4,-1,-3,2,-3,2,4,11,1,5,-19,-18,-2,-1,8,-5,-8,-13,0,-12,4,-12,11,-27,7,-24,2,0,-2,25,-1,3,-3,-1,-3,-19,-5,-34,1,8,-2,-1,-4,-20,-5,49,0,0,-2,-19,-5,-2,-1,5,-1,7,4,30,3,38,-4,27,0,0,-2,-15,-3,0,-2,-16,-1,2,-3,-11,0,0,-3,-18,-4,2,-2,-12,-5,-16,-4,-74,-10,-10,1,2,-3,-8,-1,-27,8,3,-4,-3,-1,4,-4,-20,-7,-19,-18,-11,-6,-11,-4,-13,4,4,-6,-15,-6,-3,3,-2,-4,-8,1,-14,-5,-5,2,14,12,-17,2,8,-3,-8,-7,-7,2,6,-3,0,-3,-39,-3,11,-4,-1,-1,-12,-5,-17,0,3,-4,6,1,9,-8,-12,-6,-16,2,11,-4,9,1,1,-8,-5,-4,-5,-1,-1,-5,-6,-4,-16,3,11,-5,-5,-4,-21,-1,16,-3,-3,-8,4,-6,-10,-3,5,-2,-7,-17,-7,-5,-17,2,14,-4,2,-7,-4,-2,-13,1,6,-3,-5,-1,-10,2,-1,2,5,5,-8,-5,-16,4,1,3,8,2,4,4,-13,-4,-13,3,-2,4,6,8,-20,-8,-27,-1,0,2,9,3,-13,0,-1,4,-9,2,-3,4,-5,2,2,2,-4,4,11,4,-15,-2,-1,3,2,2,-15,4,0,5,10,7,-12,-5,-21,17,-2,7,26,4,-5,0,1,2,-22,-4,-3,2,9,7,8,0,3,3,7,0,7,-5,-2,5,-8,1,-9,9,5,-8,-10,-3,1,3,-2,-1,-13,-11,-4,4,-3,15,-6,4,19,7,10,2,-12,-2,-17,-5,-4,3,-9,0,2,8,-6,1,43,17,-36,-14,-11,-1,-1,5,5,5,7,4,13,1,-26,2,-4,3,2,5,26,7,38,-4,-11,3,4,2,-16,-1,-12,2,-28,-6,12,13,31,-3,9,7,-21,-4,-24,2,7,6,9,2,20,-3,9,1,7,4,-9,-1,3,8,16,0,-16,1,6,9,9,3,-3,3,4,2,-39,0,-15,5,-20,2,-11,6,8,2,27,-1,25,-6,17,-1,-12,4,1,5,-10,3,15,0,-8,2,-32,2,-2,2,4,3,22,5,-33,-2,6,4,-4,0,-1,4,-6,3,-2,3,3,1,-6,-1,9,-9,-10,-4,1,-4,-17,-2,-16,4,-1,3,7,8,9,6,-15,-4,-1,2,7,1,-6,2,14,2,3,3,0,3,-6,3,-12,0,-1,2,8,5,-3,2,-6,-1,-7,3,5,4,-8,8,-20,-1,11,2,0,5,9,2,-46,16,6,3,-5,4,-54,9,-42,4,-41,-4,-11,2,-11,-2,-11,1,-1,-1,8,-3,-4,-1,-29,3,-24,6,28,5,-31,2,-5,2,4,3,-18,-4,-11,5,11,3,32,0,17,4,35,-2,-1,2,3,3,-10,3,-18,-4,-18,2,-15,-3,-24,5,9,3,-23,-1,-31,8,4,2,-2,1,5,3,16,2,53,5,-1,2,13,2,52,2,10,6,10,11,12,2,-53,0,-7,2,4,4,50,12,16,1,13,-3,-4,4,5,2,31,-1,7,5,-2,7,15,3,23,0,54,-11,-53,13,94,7,18,-4,2,-10,10,4,2,4,-3,1,2,4,42,-8,27,0,-28,10,-1,1,19,0,24,-1,82,-12,4,1,-2,5,8,5,-2,2,-24,6,84,0,-96,2,-7,2,7,2,15,-1,48,5,34,-3,19,5,44,-7,4,3,-16,4,21,3,155,1],[-3600,-1687,166,-4,84,-6,221,-7,-20,6,17,1,-171,9,28,2,-19,3,14,3,-2,1,-29,4,-45,-1,-27,7,-98,11,-4,2,24,-2,25,1,68,-8,56,1,23,-5,27,2,18,-3,55,-1,40,4,8,2,-13,2,45,3,41,8,8,3,-34,10,15,5,-62,8,23,3,156,5,2,1,-23,3,-1,2,-28,5,8,4,38,2,-3,2,7,2,-59,8,-21,4,-1,3,-47,1,-32,6,-7,2,5,2,38,6,-59,1,-12,3,-13,5,5,6,1,7,7,1,14,-3,19,3,28,-1,18,-2,9,-3,35,-1,40,-7,31,7,-14,3,1,4,5,0,16,-4,16,1,11,-4,14,-1,2,1,-4,4,6,1,-9,3,6,2,-2,4,-32,6,-25,-1,-21,3,27,5,57,-6,-19,6,8,4,18,0,31,7,24,1,30,-5,-7,4,30,7,42,2,19,-1,8,6,18,3,31,-3,35,2,37,-3,64,4,109,-1,37,2,21,5,69,-2,12,12,22,-4,-5,-5,8,-2,-11,-4,-4,-7,48,4,2,1,-4,4,2,1,-2,5,12,1,18,-3,1,-4,-6,-6,-18,-6,2,-1,42,0,53,-3,34,5,36,0,28,-1,13,-5,46,2,4,2,-38,7,9,4,-2,3,-23,0,-9,10,-21,2,-2,2,1,3,42,-2,36,3,-31,5,-49,1,-9,10,5,2,15,-1,2,-2,-3,-3,84,0,36,-6,23,2,20,-2,28,3,39,-3,9,1,4,3,-1,2,19,2,4,4,7,0,12,-2,-7,-6,3,-3,20,1,12,-3,20,3,16,-6,56,-7,18,2,3,2,-2,7,1,1,17,-3,-5,6,3,3,19,-3,11,-4,3,-4,39,1,2,-2,-6,-6,35,4,26,-1,21,5,83,7,23,5,16,15,-12,11,-1,10,-4,7,-14,14,-1,7,-5,4,27,1,8,5,-1,2,-8,4,5,2,2,6,5,4,-7,5,9,9,-17,0,1,9,9,3,3,-6,8,-1,0,12,15,1,1,5,-1,2,3,3,9,1,-2,2,15,1,-3,4,17,4,-5,3,0,2,6,5,14,-2,-1,4,11,2,1,4,5,-2,12,3,16,11,69,16,6,0,5,-8,-5,0,0,3,-4,0,-19,-5,-16,-10,5,-1,-2,-1,2,-3,-13,3,-4,-5,-6,3,-22,-11,-13,0,2,-4,-10,-1,1,-4,6,-2,-5,-1,-6,-6,9,-4,25,3,-3,-3,-5,0,2,-2,-3,-3,-8,4,-4,-2,-2,-4,-7,5,-12,-1,-1,-1,4,-6,-2,-2,-12,9,-10,-1,2,-2,-9,-5,7,-4,-19,1,-4,-4,2,-2,-5,-2,5,-2,-14,-2,2,-5,-4,-5,3,-2,-4,-3,16,0,-12,-4,9,-1,-5,-4,2,0,21,-3,-1,3,5,2,19,1,-15,-3,-1,-2,8,-2,-2,-5,17,-9,4,-7,9,-5,-1,-4,-4,1,-4,-2,18,-3,-4,-4,-6,-1,1,-3,13,1,7,-8,-20,-8,15,2,4,-2,-1,-3,-24,-4,31,-1,-1,-8,-11,0,0,-3,15,-1,3,-7,8,1,1,-2,-3,-5,-9,2,-7,-2,-22,3,7,-7,11,-1,6,-3,-6,-5,-9,1,-6,-3,16,-1,-16,-4,21,1,2,-1,-6,-4,-25,1,8,-7,-10,-3,-7,4,-10,1,0,-4,-14,-2,11,-1,2,-2,-21,-3,20,-1,-1,-2,-60,-11,-59,-7,-18,-6,-32,-2,-69,3,-39,-1,-2,-1,3,-3,28,-11,58,-4,0,-2,-13,-5,-26,-5,-116,9,-20,-2,83,-12,-2,-4,-6,-2,-49,-1,-46,8,-24,8,11,-8,-9,0,2,-4,39,-10,15,-8,7,0,1,4,7,1,79,-3,3,-5,-10,-5,-62,-2,29,-3,36,1,14,-6,12,-9,41,-1,47,5,19,-6,23,0,9,-4,52,-6,64,-3,4,-1,-8,-1,-61,-1,29,-2,-40,-2,6,-1,-1,-4,4,-2,16,-1,87,3,-44,-7,17,-9,14,0,0,-2,-8,-5,3,-1,39,-1,74,19,36,6,67,4,88,1,4,-4,-9,-6,29,0,28,4,50,21,48,6,31,-3,25,3,12,5,81,4,6,3,29,2,120,5,3,2,-18,2,-113,3,-5,2,0,4,-2,3,-7,1,-47,-3,-24,3,-41,7,1,6,14,8,19,6,9,6,30,6,11,0,62,16,94,12,119,6,-9,4,26,17,36,0,22,9,-1,2,-32,-1,5,3,-11,2,1,4,17,7,29,0,3,2,-6,5,22,-1,34,8,11,10,-1,3,-23,3,-4,4,8,2,22,-5,7,5,9,3,-6,3,2,1,20,-4,12,-10,19,2,2,7,-6,5,3,2,36,3,7,-3,-10,-6,0,-4,70,1,12,-3,19,4,10,-9,22,9,27,5,110,10,6,3,16,-2,13,5,36,-10,15,-1,25,11,-6,3,8,0,5,-4,10,-2,40,1,12,3,6,-5,28,-3,7,5,11,2,4,-2,-3,-7,7,-5,33,1,13,12,13,-5,-1,-4,14,-2,8,2,8,6,4,0,8,-3,0,-3,7,-4,35,-2,70,14,28,1,24,5,8,8,-2,4,-7,7,2,4,16,4,15,-1,0,-2,-9,-4,1,-2,16,0,15,-12,25,1,10,-3,14,1,22,-8,-1,3,17,11,3,10,7,3,44,9,11,5,69,10,-2,4,5,3,16,-2,-5,-4,8,-4,14,1,4,-6,5,4,0,6,11,5,-10,1,-5,3,16,2,15,-5,11,0,-1,8,-4,1,-1,3,2,3,31,9,35,3,33,-2,21,-8,13,-2,4,-3,-4,-2,-17,1,7,-4,-14,-7,7,-1,12,4,18,1,22,-5,10,-5,25,2,44,-5,20,3,93,-8,24,3,2,-2,-1,-4,8,-8,-9,-6,2,-10,-15,-2,0,-2,6,-4,-2,-4,-18,0,-19,-8,14,-3,21,2,5,-3,-1,-5,-7,-7,-16,-7,-12,-12,-11,-19,-8,-4,16,-3,13,4,0,7,9,5,23,2,35,16,9,16,20,8,1,6,10,5,13,2,12,-3,22,1,9,7,34,9,14,8,1,5,10,4,59,10,26,2,24,10,24,-1,46,7,34,0,47,6,41,-4,15,4,14,-3,31,3,12,-2,11,3,12,-4,10,0,31,6,10,8,25,2,90,-12,46,-9,23,8,0,4,6,4,44,6,12,-3,13,-8,19,-4,7,-4,-8,-6,-25,-3,-2,-3,3,-2,53,8,40,-2,30,4,-26,-7,5,-1,47,5,14,5,35,5,17,-2,12,6,9,1,16,-3,4,-5,14,-6,29,-1,5,1,10,12,7,3,67,4,15,-4,2,-4,21,7,24,-6,16,2,18,-4,74,-5,15,-4,21,2,3,-4,9,2,5,-3,-12,-14,23,4,17,1,17,-7,1,-3,-2,-3,6,-2,27,-2,50,2,2,-1,2,-7,3,-1,5,2,36,-2,7,1,2,8,2,1,32,-14,40,-6,9,2,37,-6,6,-5,2,-4,17,-7,7,-11,16,-4,2,2,-6,10,13,3,14,-6,13,-1,8,3,63,-6,12,-8,40,-9,6,5,8,-9,-13,-2,-3,-3,-2,-6,6,1,-1,-4,-35,3,28,-7,-6,-6,-10,-3,-13,3,-25,-2,-14,4,8,-5,17,-4,-37,-4,5,-3,-15,-3,-4,10,-7,0,-1,-3,5,-8,-4,-2,12,-10,-33,0,-7,3,-5,-4,-11,-4,-1,-7,-3,-2,-30,-2,26,-2,1,-3,11,-5,-7,-6,6,-2,1,-4,-3,-2,2,-4,-6,-4,13,-2,10,-7,3,-6,13,-4,1,-3,-9,-3,13,-2,15,5,5,-5,28,-4,0,-4,-19,3,-29,-1,-40,-6,-20,7,-3,-3,9,-7,-22,0,-7,-3,3,-5,-13,-3,7,-2,-9,-3,10,-1,3,-2,-36,-6,-4,-2,42,-1,-3,-3,7,-3,-12,-1,9,-2,0,-6,-5,-3,63,-15,-49,-6,3,-2,34,-1,35,4,47,-9,4,-4,6,-1,10,1,10,-1,-7,-4,-12,0,9,-2,59,-2,17,-4,154,-12,-7192,-2]]}';

// src/shareMap.ts
var LAND_PATH = "/s/map/land-v1.json";
function landHeaders() {
  return {
    "content-type": "application/json; charset=utf-8",
    "cache-control": "public, max-age=604800, immutable",
    "cross-origin-resource-policy": "same-origin",
    "x-content-type-options": "nosniff",
    "x-robots-tag": "noindex, nofollow"
  };
}
function handleMapAsset(req, url) {
  if (url.pathname !== LAND_PATH) return null;
  if (req.method !== "GET" && req.method !== "HEAD") throw new HttpError(405, "method_not_allowed");
  return new Response(req.method === "HEAD" ? null : LAND_JSON, { headers: landHeaders() });
}

// src/sharePage.ts
var CSS = String.raw`
:root{--route:#C2187A;--sky:#0B7DA3;--ok:#1A7F4B;--warn:#9A5B00;--bad:#C62F2F;--card:#FFFFFF;--ground:#EEF1F5;--line:#D5DBE3;--muted:#5A6678;--ink:#0B1220;--tile:#0B1220;--tileInk:#FFFFFF;--sea:#DCE6F1;--land:#F8FAFC;--coast:#B4C1D1}
@media (prefers-color-scheme:dark){:root{--route:#FF4FB8;--sky:#4FD2FF;--ok:#3CCF8E;--warn:#FFB547;--bad:#FF6B6B;--card:#111A27;--ground:#070B12;--line:#223044;--muted:#8B98AB;--ink:#EEF2F7;--tile:#F2F5FA;--tileInk:#070B12;--sea:#08111D;--land:#18253A;--coast:#2C3F5C}}
@media (prefers-contrast:more){:root{--muted:#38424F;--line:#9AA5B4;--coast:#6E7C8E}}
@media (prefers-contrast:more) and (prefers-color-scheme:dark){:root{--muted:#C3CCD8;--line:#4A5D78;--coast:#7D8FA8}}
*{box-sizing:border-box}
html{-webkit-text-size-adjust:100%;text-size-adjust:100%}
body{margin:0;min-height:100vh;background:var(--ground);color:var(--ink);font:16px/1.4 -apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,"Helvetica Neue",Arial,sans-serif;padding:env(safe-area-inset-top) env(safe-area-inset-right) env(safe-area-inset-bottom) env(safe-area-inset-left)}
main{max-width:560px;margin:0 auto;padding:20px 16px 32px}
.rounded,h1,.iata,.big,dd,.badge,.mark,.count{font-family:ui-rounded,"SF Pro Rounded",-apple-system,BlinkMacSystemFont,system-ui,sans-serif}
.top{display:flex;align-items:center;justify-content:space-between;margin-bottom:14px}
.mark{font-size:20px;font-weight:800;letter-spacing:-.02em}
.mark::after{content:"";display:inline-block;width:22px;height:2px;margin-left:6px;vertical-align:middle;border-radius:1px;background:linear-gradient(90deg,var(--route),transparent)}
.live{display:inline-flex;align-items:center;gap:6px;font-size:13px;font-weight:700;color:var(--sky)}
.live::before{content:"";width:8px;height:8px;border-radius:50%;background:var(--sky);animation:pulse 2s ease-in-out infinite}
@keyframes pulse{50%{opacity:.3}}
.card{background:var(--card);border:1px solid var(--line);border-radius:22px;padding:18px;margin-bottom:14px}
.head{display:flex;align-items:center;gap:12px}
.badge{flex:none;display:grid;place-items:center;width:46px;height:46px;border-radius:12px;background:var(--tile);color:var(--tileInk);font-size:16px;font-weight:800}
.title{flex:1;min-width:0}
h1{margin:0;font-size:26px;font-weight:800;line-height:1.1;letter-spacing:-.01em}
.title p{margin:2px 0 0;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.muted{color:var(--muted);font-size:14px}
.pill{flex:none;padding:6px 11px;border-radius:999px;font-size:13px;font-weight:700;color:var(--muted);background:color-mix(in srgb,currentColor 14%,transparent)}
.pill.sky,.delay.sky{color:var(--sky)}.pill.ok,.delay.ok{color:var(--ok)}.pill.warn,.delay.warn{color:var(--warn)}.pill.bad,.delay.bad{color:var(--bad)}
.route{display:flex;align-items:center;gap:12px;margin:22px 0 6px}
.end{flex:none;min-width:64px;max-width:34%}.end.right{text-align:right}
.end .muted{white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.iata{font-size:36px;font-weight:800;line-height:1;letter-spacing:-.02em}
.track{position:relative;flex:1;height:24px;--p:0}
.track::before{content:"";position:absolute;left:0;right:0;top:11px;border-top:2px dashed var(--line)}
.track-flown{position:absolute;left:0;top:11px;height:2px;width:calc(var(--p) * 100%);border-radius:1px;background:var(--route);transition:width .6s ease}
.plane{position:absolute;top:0;left:calc(var(--p) * 100% - 12px);width:24px;height:24px;fill:var(--route);transform:rotate(90deg);transition:left .6s ease}
.delay{margin:12px 0 0;font-weight:700}
.count{margin:4px 0 0;font-size:22px;font-weight:800;font-variant-numeric:tabular-nums}
.times{display:grid;grid-template-columns:1fr 1fr;gap:12px;margin-top:16px}
.side{background:var(--ground);border-radius:16px;padding:14px;min-width:0}
h2{margin:0 0 6px;font-size:12px;font-weight:700;letter-spacing:.06em;text-transform:uppercase;color:var(--muted)}
.kind{font-size:13px;color:var(--muted)}
.big{font-size:30px;font-weight:700;line-height:1.1;font-variant-numeric:tabular-nums}
.was{font-size:14px;color:var(--muted);text-decoration:line-through;font-variant-numeric:tabular-nums}
dl{display:flex;flex-wrap:wrap;gap:6px 18px;margin:12px 0 0}
dt{font-size:12px;color:var(--muted)}
dd{margin:0;font-size:20px;font-weight:700;line-height:1.2}
.eta{margin:14px 0 0;padding:12px 14px;border-radius:14px;background:color-mix(in srgb,var(--sky) 12%,transparent)}
.eta p{margin:0}
.eta strong{font-variant-numeric:tabular-nums}
.pos{margin-top:14px}
.pos p{margin:0}
.mapwrap{position:relative;border-radius:16px;overflow:hidden;background:var(--sea)}
canvas{display:block;width:100%;height:240px}
.legend{display:flex;flex-wrap:wrap;gap:6px 16px;margin:10px 0 0;padding:0;list-style:none;font-size:13px;color:var(--muted)}
.legend li{display:flex;align-items:center;gap:6px}
.sw{display:inline-block;width:20px;height:0}
.sw.flown{border-top:3px solid var(--route)}
.sw.plan{border-top:2px dashed var(--route)}
.sw.dot{width:10px;height:10px;border-radius:50%;background:var(--sky)}
.sw.dot.est{background:transparent;border:2px dashed var(--sky)}
.note{margin:8px 0 0}
.msg p{margin:0;text-align:center}
.err{color:var(--warn)}
.stale{text-align:center;font-weight:600;margin:0 0 14px}
footer{text-align:center;font-size:14px}
footer p{margin:4px 0}
[hidden]{display:none!important}
@media (max-width:360px){.times{grid-template-columns:1fr}.iata{font-size:30px}}
@media (prefers-reduced-motion:reduce){.live::before{animation:none}.track-flown,.plane{transition:none}}
`;
var JS = String.raw`
(function () {
  "use strict";
  var LABELS = { scheduled: "Scheduled", checkIn: "Check-in open", boarding: "Boarding", gateClosed: "Gate closed", taxiOut: "Taxiing", enRoute: "In the air", landed: "Landed", arrived: "Arrived", cancelled: "Cancelled", diverted: "Diverted", unknown: "Unknown" };
  var DEPARTED = ["taxiOut", "enRoute", "landed", "arrived", "diverted"];
  var REFRESH_MS = 60000;
  var LAND_PATH = "/s/map/land-v1.json";
  var PLANE = "M12 1.5c.8 0 1.3.9 1.3 2.2v5.2l8.2 4.6v2.1l-8.2-2.4v5l2.4 1.8v1.6L12 20.7l-3.7.9V20l2.4-1.8v-5l-8.2 2.4v-2.1l8.2-4.6V3.7c0-1.3.5-2.2 1.3-2.2z";
  var RAD = Math.PI / 180, EARTH_KM = 6371;
  // The sharer's unit when the app sends one (summary.units), else the viewer's language.
  var LOCALE_MILES = /^en-(US|LR)|^my\b/i.test(navigator.language || "");
  var MILES = LOCALE_MILES;
  var path = location.pathname.replace(/\/+$/, "");
  var match = /\/s\/([A-Za-z0-9_-]{22})$/.exec(path);
  var id = match ? match[1] : null;
  var key = null, summary = null, meta = null, lastLoad = 0, failed = false, stopped = false, timers = [];
  var land = null, landAsked = false;

  function $(x) { return document.getElementById(x); }
  function text(el, s) { el.textContent = s == null ? "" : String(s); }
  function num(x) { return typeof x === "number" && isFinite(x); }
  function bytes(b64) {
    var s = atob(b64.replace(/-/g, "+").replace(/_/g, "/") + "===".slice((b64.length + 3) % 4));
    var out = new Uint8Array(s.length);
    for (var i = 0; i < s.length; i++) out[i] = s.charCodeAt(i);
    return out;
  }
  function fmt(ms, tz, opts) {
    if (!num(ms)) return "";
    try {
      if (tz) opts.timeZone = tz;
      return new Intl.DateTimeFormat(undefined, opts).format(new Date(ms));
    } catch (e) {
      delete opts.timeZone;
      return new Intl.DateTimeFormat(undefined, opts).format(new Date(ms));
    }
  }
  function clock(ms, tz) { return fmt(ms, tz, { hour: "numeric", minute: "2-digit" }); }
  // "EST", "BST", "GMT", or the place ("Delhi time") where the browser only has an offset like "GMT+5:30".
  function zoneName(ms, tz, city) {
    if (!num(ms) || !tz) return "";
    var name = "";
    try {
      var parts = new Intl.DateTimeFormat(undefined, { timeZone: tz, timeZoneName: "short" }).formatToParts(new Date(ms));
      for (var i = 0; i < parts.length; i++) if (parts[i].type === "timeZoneName") name = parts[i].value;
    } catch (e) {}
    if (!name || !/^(GMT|UTC)?[+\-\u2212]/.test(name)) return name;
    if (/^(GMT|UTC)[+\-\u2212]0?0?(:?00)?$/.test(name)) return "GMT";
    var place = city || (tz.indexOf("/") > 0 && tz.indexOf("Etc/") !== 0 ? tz.slice(tz.lastIndexOf("/") + 1).replace(/_/g, " ") : "");
    return place ? place + " time" : name;
  }
  function duration(min) {
    min = Math.abs(Math.round(min));
    if (min < 60) return min + " min";
    var h = Math.floor(min / 60), m = min % 60;
    return m ? h + " h " + m + " min" : h + " h";
  }
  function ago(ms) {
    var min = Math.max(0, Math.floor((Date.now() - ms) / 60000));
    return min < 1 ? "just now" : duration(min) + " ago";
  }
  function distance(km) {
    var v = MILES ? km / 1.609344 : km;
    return Math.round(v).toLocaleString() + (MILES ? " mi" : " km");
  }
  // Ground speed in the same system as the distances: mph with miles, km/h otherwise.
  function speed(kt) {
    return Math.round(MILES ? kt * 1.150779 : kt * 1.852).toLocaleString() + (MILES ? " mph" : " km/h");
  }
  function best(e) { return e.act || e.est || e.sched; }
  function landed(s) { return s.status === "landed" || s.status === "arrived"; }
  function departed(s) { return DEPARTED.indexOf(s.status) >= 0; }
  function inAir(s) { return s.status === "enRoute" || s.status === "taxiOut"; }
  function hasPlace(e) { return !!e && num(e.lat) && num(e.lon) && !(e.lat === 0 && e.lon === 0); }
  // When it lands: the estimate from its speed and distance, else the landing time the app sent, else the gate time.
  function landingTime(s) {
    if (s.eta && num(s.eta.at)) return s.eta.at;
    if (num(s.ldg)) return s.ldg;
    return best(s.arr);
  }

  // Geometry: points are [lat, lon] in degrees.

  function distKm(a, b) {
    var p1 = a[0] * RAD, p2 = b[0] * RAD, dp = p2 - p1, dl = (b[1] - a[1]) * RAD;
    var h = Math.sin(dp / 2) * Math.sin(dp / 2) + Math.cos(p1) * Math.cos(p2) * Math.sin(dl / 2) * Math.sin(dl / 2);
    return 2 * EARTH_KM * Math.asin(Math.min(1, Math.sqrt(h)));
  }
  function toXYZ(p) { var la = p[0] * RAD, lo = p[1] * RAD; return [Math.cos(la) * Math.cos(lo), Math.cos(la) * Math.sin(lo), Math.sin(la)]; }
  // The point a fraction f of the way along the great circle from a to b.
  function along(a, b, f) {
    var A = toXYZ(a), B = toXYZ(b);
    var d = Math.acos(Math.max(-1, Math.min(1, A[0] * B[0] + A[1] * B[1] + A[2] * B[2])));
    if (d < 1e-9) return [a[0], a[1]];
    var s = Math.sin(d), u = Math.sin((1 - f) * d) / s, v = Math.sin(f * d) / s;
    var x = u * A[0] + v * B[0], y = u * A[1] + v * B[1], z = u * A[2] + v * B[2];
    return [Math.atan2(z, Math.sqrt(x * x + y * y)) / RAD, Math.atan2(y, x) / RAD];
  }
  function greatCircle(a, b) {
    var n = Math.max(8, Math.min(128, Math.ceil(distKm(a, b) / 80))), out = [];
    for (var i = 0; i <= n; i++) out.push(along(a, b, i / n));
    return out;
  }
  function bearing(a, b) {
    var p1 = a[0] * RAD, p2 = b[0] * RAD, dl = (b[1] - a[1]) * RAD;
    var y = Math.sin(dl) * Math.cos(p2), x = Math.cos(p1) * Math.sin(p2) - Math.sin(p1) * Math.cos(p2) * Math.cos(dl);
    return (Math.atan2(y, x) / RAD + 360) % 360;
  }
  function wrapNear(lon, ref) {
    while (lon - ref > 180) lon -= 360;
    while (lon - ref < -180) lon += 360;
    return lon;
  }
  function mercY(lat) {
    lat = Math.max(-82, Math.min(82, lat));
    return Math.log(Math.tan(Math.PI / 4 + lat * RAD / 2));
  }

  // Where to draw the plane, and whether that is a live fix or an estimate. Between uploads it moves on from the last
  // fix along the great circle to the destination at its last ground speed (at most 45 minutes on); with no fix at
  // all, it sits where the timetable puts it.
  function planeAt(s, now) {
    if (!departed(s) || landed(s) || s.status === "diverted" || !hasPlace(s.dep) || !hasPlace(s.arr)) return null;
    var dep = [s.dep.lat, s.dep.lon], arr = [s.arr.lat, s.arr.lon];
    var p = s.pos;
    if (p && num(p.lat) && num(p.lon) && num(p.at)) {
      var here = [p.lat, p.lon], age = Math.max(0, now - p.at);
      var hdg = num(p.hdg) ? p.hdg : bearing(here, arr);
      if (age <= 180000 || !num(p.kt) || p.kt < 100 || age > 45 * 60000) {
        return { at: here, hdg: hdg, live: age <= 180000, fix: p.at };
      }
      var left = distKm(here, arr), moved = Math.min(left - 5, p.kt * 1.852 * age / 3600000);
      if (moved <= 0 || left <= 5) return { at: here, hdg: hdg, live: false, fix: p.at };
      var to = along(here, arr, moved / left);
      return { at: to, hdg: bearing(to, arr), live: false, fix: p.at, from: here };
    }
    if (s.status !== "enRoute") return null;
    var start = best(s.dep), end = landingTime(s);
    if (!num(start) || !num(end) || end <= start) return null;
    var f = Math.max(0.02, Math.min(0.98, (now - start) / (end - start)));
    var q = along(dep, arr, f);
    return { at: q, hdg: bearing(q, arr), live: false, fix: null };
  }

  // Map

  function loadLand() {
    if (landAsked) return;
    landAsked = true;
    fetch(LAND_PATH, { credentials: "omit", headers: { accept: "application/json" } })
      .then(function (r) { return r.ok ? r.json() : null; })
      .then(function (j) {
        if (!j || !Array.isArray(j.rings) || !num(j.unit)) return;
        var rings = [];
        for (var i = 0; i < j.rings.length; i++) {
          var flat = j.rings[i], x = 0, y = 0, ring = [];
          for (var k = 0; k + 1 < flat.length; k += 2) {
            x += flat[k]; y += flat[k + 1];
            ring.push([y * j.unit, x * j.unit]);
          }
          if (ring.length > 2) rings.push(ring);
        }
        land = rings;
        if (summary && !stopped) drawMap();
      })
      .catch(function () {});
  }

  function css(name) { return getComputedStyle(document.documentElement).getPropertyValue(name).trim() || "#888888"; }

  function drawMap() {
    var s = summary;
    var card = $("mapCard");
    if (!s || !hasPlace(s.dep) || !hasPlace(s.arr)) { card.hidden = true; return; }
    card.hidden = false;
    loadLand();
    var canvas = $("map");
    var ctx = canvas.getContext ? canvas.getContext("2d") : null;
    var now = Date.now();
    var dep = [s.dep.lat, s.dep.lon], arr = [s.arr.lat, s.arr.lon];
    var plane = planeAt(s, now);
    var trk = [];
    if (Array.isArray(s.trk) && departed(s)) {
      for (var i = 0; i < s.trk.length; i++) {
        var t = s.trk[i];
        if (t && num(t[0]) && num(t[1])) trk.push([t[0], t[1]]);
      }
    }
    var done = landed(s);
    var flown = [], ahead = [];
    if (s.status === "cancelled" || !departed(s)) {
      ahead = greatCircle(dep, arr);
    } else if (done || s.status === "diverted") {
      flown = trk.length > 1 ? trk : (done ? greatCircle(dep, arr) : []);
      if (!flown.length) ahead = greatCircle(dep, arr);
    } else {
      var tip = plane ? (plane.from || plane.at) : null;
      flown = trk.length > 1 ? trk.slice() : (tip ? greatCircle(dep, tip) : []);
      if (tip && trk.length > 1) flown.push(tip);
      ahead = greatCircle(plane ? plane.at : dep, arr);
    }
    var guess = plane && plane.from ? [plane.from, plane.at] : [];

    // Legend and words first: they matter more than the picture, and need no canvas.
    $("lgFlown").hidden = flown.length < 2;
    $("lgPlan").hidden = ahead.length < 2;
    $("lgLive").hidden = !(plane && plane.live);
    $("lgEst").hidden = !(plane && !plane.live);
    var note;
    if (s.status === "cancelled") note = "The planned route. This flight is cancelled.";
    else if (!departed(s)) note = "The planned route. The plane shows here once it takes off.";
    else if (s.status === "diverted") note = s.div ? "The flight was diverted to " + s.div + "." : "The flight was diverted to another airport.";
    else if (done) note = trk.length > 1 ? "The path the plane flew." : "The route it flew.";
    else if (!plane) note = "The planned route. No position yet.";
    else if (plane.live) note = "Live position as of " + clock(plane.fix) + " (" + ago(plane.fix) + ").";
    else if (plane.fix) note = "Estimated: moved on from its last position at " + clock(plane.fix) + " (" + ago(plane.fix) + ") at its last speed.";
    else note = "Estimated from the timetable. No live position yet.";
    if (plane && !done) note += " " + distance(distKm(plane.at, arr)) + " to " + s.arr.code + ".";
    text($("mapNote"), note);
    canvas.setAttribute("aria-label", "Map of the route from " + s.dep.code + " to " + s.arr.code + ". " + note);
    if (!ctx) return;

    // Size: the card's width, a bit wider than tall, sharp on high-density screens.
    var w = Math.max(200, Math.round($("mapWrap").clientWidth || 320));
    var h = Math.round(Math.max(200, Math.min(360, w * 0.62)));
    var dpr = Math.min(3, window.devicePixelRatio || 1);
    if (canvas.width !== Math.round(w * dpr) || canvas.height !== Math.round(h * dpr)) {
      canvas.width = Math.round(w * dpr);
      canvas.height = Math.round(h * dpr);
      canvas.style.height = h + "px";
    }
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);

    // Fit everything drawn into the view (Web Mercator around the route, across the date line too).
    var all = [dep, arr].concat(flown, ahead, guess);
    var refLon = dep[1], minLon = Infinity, maxLon = -Infinity, minY = Infinity, maxY = -Infinity;
    for (var a = 0; a < all.length; a++) {
      refLon = wrapNear(all[a][1], refLon);
      if (refLon < minLon) minLon = refLon;
      if (refLon > maxLon) maxLon = refLon;
      var my = mercY(all[a][0]);
      if (my < minY) minY = my;
      if (my > maxY) maxY = my;
    }
    var cx = (minLon + maxLon) / 2 * RAD, cy = (minY + maxY) / 2, centerLon = cx / RAD;
    var spanX = Math.max((maxLon - minLon) * RAD, 0.07), spanY = Math.max(maxY - minY, 0.05);
    var scale = Math.min((w * 0.82) / spanX, (h * 0.72) / spanY);
    var viewHalf = (w / 2) / scale / RAD;
    function X(lon) { return w / 2 + (lon * RAD - cx) * scale; }
    function Y(lat) { return h / 2 - (mercY(lat) - cy) * scale; }
    function px(p) { return [X(wrapNear(p[1], centerLon)), Y(p[0])]; }

    ctx.clearRect(0, 0, w, h);
    ctx.fillStyle = css("--sea");
    ctx.fillRect(0, 0, w, h);

    if (land) {
      ctx.beginPath();
      for (var r = 0; r < land.length; r++) {
        var ring = land[r], lon = wrapNear(ring[0][1], centerLon), xs = [lon], lo = lon, hi = lon, north = ring[0][0], south = ring[0][0];
        for (var k = 1; k < ring.length; k++) {
          lon = wrapNear(ring[k][1], lon);
          xs.push(lon);
          if (lon < lo) lo = lon;
          if (lon > hi) hi = lon;
          if (ring[k][0] > north) north = ring[k][0];
          if (ring[k][0] < south) south = ring[k][0];
        }
        if (Y(south) < -4 || Y(north) > h + 4) continue;
        for (var off = -360; off <= 360; off += 360) {
          if (hi + off < centerLon - viewHalf - 1 || lo + off > centerLon + viewHalf + 1) continue;
          for (var m = 0; m < ring.length; m++) {
            if (m === 0) ctx.moveTo(X(xs[m] + off), Y(ring[m][0])); else ctx.lineTo(X(xs[m] + off), Y(ring[m][0]));
          }
          ctx.closePath();
        }
      }
      ctx.fillStyle = css("--land");
      ctx.fill();
      ctx.lineWidth = 0.8;
      ctx.strokeStyle = css("--coast");
      ctx.stroke();
    }

    var route = css("--route"), cardColour = css("--card"), ink = css("--ink"), sky = css("--sky");
    function trace(pts) {
      ctx.beginPath();
      var lon = wrapNear(pts[0][1], centerLon);
      ctx.moveTo(X(lon), Y(pts[0][0]));
      for (var i = 1; i < pts.length; i++) {
        lon = wrapNear(pts[i][1], lon);
        ctx.lineTo(X(lon), Y(pts[i][0]));
      }
    }
    function line(pts, width, colour, dash, halo) {
      if (pts.length < 2) return;
      ctx.save();
      ctx.lineJoin = "round";
      ctx.lineCap = "round";
      if (halo) {
        trace(pts);
        ctx.setLineDash([]);
        ctx.lineWidth = width + 4;
        ctx.strokeStyle = cardColour;
        ctx.globalAlpha = 0.85;
        ctx.stroke();
        ctx.globalAlpha = 1;
      }
      trace(pts);
      ctx.setLineDash(dash || []);
      ctx.lineWidth = width;
      ctx.strokeStyle = colour;
      ctx.stroke();
      ctx.restore();
    }
    line(ahead, 2, route, [6, 6], false);
    line(flown, 3, route, null, true);
    line(guess, 2.5, route, [2, 5], false);

    function airport(p, code) {
      var q = px(p);
      ctx.save();
      ctx.beginPath();
      ctx.arc(q[0], q[1], 5, 0, Math.PI * 2);
      ctx.fillStyle = cardColour;
      ctx.fill();
      ctx.lineWidth = 2.5;
      ctx.strokeStyle = ink;
      ctx.stroke();
      ctx.font = "800 13px ui-rounded, -apple-system, BlinkMacSystemFont, system-ui, sans-serif";
      ctx.textBaseline = "middle";
      var left = q[0] > w - 60;
      ctx.textAlign = left ? "right" : "left";
      var tx = left ? q[0] - 9 : q[0] + 9, ty = Math.max(10, Math.min(h - 10, q[1] - 12));
      ctx.lineJoin = "round";
      ctx.lineWidth = 4;
      ctx.strokeStyle = cardColour;
      ctx.strokeText(code, tx, ty);
      ctx.fillStyle = ink;
      ctx.fillText(code, tx, ty);
      ctx.restore();
    }
    airport(dep, s.dep.code);
    airport(arr, s.arr.code);

    if (plane) {
      var q = px(plane.at);
      ctx.save();
      ctx.beginPath();
      ctx.arc(q[0], q[1], 17, 0, Math.PI * 2);
      ctx.fillStyle = sky;
      ctx.globalAlpha = 0.16;
      ctx.fill();
      ctx.globalAlpha = 1;
      ctx.lineWidth = 1.5;
      ctx.strokeStyle = sky;
      if (!plane.live) ctx.setLineDash([3, 3]);
      ctx.stroke();
      ctx.setLineDash([]);
      ctx.translate(q[0], q[1]);
      ctx.rotate(plane.hdg * RAD);
      ctx.translate(-12, -12);
      if (typeof Path2D === "function") {
        var shape = new Path2D(PLANE);
        ctx.lineJoin = "round";
        ctx.lineWidth = 2.5;
        ctx.strokeStyle = cardColour;
        ctx.stroke(shape);
        ctx.fillStyle = route;
        ctx.fill(shape);
      } else {
        ctx.beginPath();
        ctx.arc(12, 12, 5, 0, Math.PI * 2);
        ctx.fillStyle = route;
        ctx.fill();
      }
      ctx.restore();
    }
  }

  // Page

  function message(s, isError) {
    text($("msgText"), s);
    $("msgText").className = isError ? "err" : "";
    $("msg").hidden = false;
  }
  function finish(s, isError) {
    stopped = true;
    summary = null;
    timers.forEach(clearInterval);
    $("flight").hidden = true;
    $("mapCard").hidden = true;
    $("stale").hidden = true;
    $("updated").hidden = true;
    $("ends").hidden = true;
    message(s, isError);
  }

  function side(el, e, isDep) {
    var q = function (f) { return el.querySelector('[data-f="' + f + '"]'); };
    var b = best(e);
    text(q("kind"), e.act ? (isDep ? "Departed" : "Arrived") : e.est ? "Expected" : "Scheduled");
    text(q("time"), clock(b, e.tz));
    var moved = num(e.sched) && num(b) && Math.abs(b - e.sched) >= 60000;
    text(q("was"), moved ? clock(e.sched, e.tz) : "");
    q("was").hidden = !moved;
    var zone = zoneName(b, e.tz, e.city);
    text(q("date"), fmt(b, e.tz, { weekday: "short", day: "numeric", month: "short" }) + (zone ? " · " + zone : ""));
    text(q("terminal"), e.terminal || "-");
    text(q("gate"), e.gate || "-");
    var belt = q("belt");
    if (belt) {
      text(belt, e.belt || "");
      belt.parentNode.hidden = !e.belt;
    }
  }

  function countdown(s, now) {
    if (s.status === "cancelled" || s.status === "diverted") return "";
    if (!departed(s)) {
      var d = best(s.dep);
      if (!num(d)) return "";
      return d - now > 60000 ? "Departs in " + duration((d - now) / 60000) : "Departing now";
    }
    if (!landed(s)) {
      var l = landingTime(s);
      if (!num(l)) return "";
      var about = s.eta && num(s.eta.at) ? "about " : "";
      return l - now > 60000 ? "Lands in " + about + duration((l - now) / 60000) : "Landing now";
    }
    if (s.status === "arrived") return "At the gate";
    var when = num(s.ldg) ? s.ldg : best(s.arr);
    return num(when) && now - when < 6 * 3600000 ? "Landed " + ago(when) : "Landed";
  }

  function render() {
    var s = summary, now = Date.now();
    MILES = s.units === "mi" ? true : s.units === "km" ? false : LOCALE_MILES;
    var gone = departed(s);
    var delay = Math.round((gone ? s.arr.delay : s.dep.delay) || 0);
    var tone = s.status === "cancelled" || s.status === "diverted" ? "bad" : delay >= 15 ? "warn" : inAir(s) ? "sky" : "ok";

    text($("code"), String(s.airlineCode || s.number || "").replace(/\s.*$/, "").slice(0, 3));
    text($("number"), s.number);
    text($("airline"), s.airline);
    text($("status"), LABELS[s.status] || LABELS.unknown);
    $("status").className = "pill " + tone;
    text($("fromCode"), s.dep.code);
    text($("fromCity"), s.dep.city);
    text($("toCode"), s.arr.code);
    text($("toCity"), s.arr.city);

    var p = 0;
    if (landed(s)) p = 1;
    else if (gone && s.status !== "diverted") {
      var a = best(s.dep), z = landingTime(s);
      p = z > a ? (now - a) / (z - a) : 0;
    }
    $("track").style.setProperty("--p", String(Math.min(1, Math.max(0, p))));

    var d = $("delay");
    if (s.status === "cancelled") { text(d, "This flight is cancelled."); d.className = "delay bad"; }
    else if (s.status === "diverted") { text(d, s.div ? "This flight was diverted to " + s.div + "." : "This flight was diverted."); d.className = "delay bad"; }
    else {
      var lead = landed(s) ? "Landed" : gone ? "Arriving" : "Departing";
      if (Math.abs(delay) < 5) { text(d, lead + " on time"); d.className = "delay ok"; }
      else if (delay > 0) { text(d, lead + " " + duration(delay) + " late"); d.className = "delay " + (delay >= 15 ? "warn" : ""); }
      else { text(d, lead + " " + duration(delay) + " early"); d.className = "delay ok"; }
    }
    var c = countdown(s, now);
    text($("count"), c);
    $("count").hidden = !c;

    side($("dep"), s.dep, true);
    side($("arr"), s.arr, false);

    // The landing worked out from the plane's own speed and distance, beside the airline's time when they differ.
    var eta = s.eta;
    if (eta && num(eta.at) && gone && !landed(s) && s.status !== "diverted") {
      text($("etaTime"), clock(eta.at, s.arr.tz));
      // One distance for the whole page: the same "to go" figure as the position line when the plane's place is known.
      var left = s.pos && num(s.pos.lat) && num(s.pos.lon) && hasPlace(s.arr) ? distKm([s.pos.lat, s.pos.lon], [s.arr.lat, s.arr.lon]) : eta.km;
      var why = "From its speed and distance" + (num(left) ? ", " + distance(left) + " to go" : "") + ".";
      if (num(s.ldg) && Math.abs(s.ldg - eta.at) > 10 * 60000) why += " The airline's time is " + clock(s.ldg, s.arr.tz) + ".";
      text($("etaWhy"), why);
      $("eta").hidden = false;
    } else {
      $("eta").hidden = true;
    }

    var pos = s.pos;
    if (pos && num(pos.lat) && num(pos.lon) && !landed(s)) {
      var parts = [];
      if (num(pos.alt)) parts.push(Math.round(pos.alt).toLocaleString() + " ft");
      if (num(pos.kt)) parts.push(speed(pos.kt));
      if (hasPlace(s.arr)) parts.push(distance(distKm([pos.lat, pos.lon], [s.arr.lat, s.arr.lon])) + " to go");
      else parts.push(Math.abs(pos.lat).toFixed(2) + "°" + (pos.lat >= 0 ? "N" : "S") + ", " + Math.abs(pos.lon).toFixed(2) + "°" + (pos.lon >= 0 ? "E" : "W"));
      if (num(pos.at)) parts.push("seen " + ago(pos.at));
      text($("posText"), parts.join(" · "));
      $("pos").hidden = false;
    } else {
      $("pos").hidden = true;
    }

    document.title = s.number + " " + s.dep.code + " to " + s.arr.code + " · Contrail";
    $("flight").hidden = false;
    drawMap();

    var updated = num(s.updated) ? s.updated : meta.updatedAt;
    text($("updated"), (failed ? "Couldn't refresh just now. " : "") + "Updated " + ago(updated));
    $("updated").className = failed ? "err" : "";
    $("updated").hidden = false;
    var quiet = meta && num(meta.updatedAt) ? now - meta.updatedAt : 0;
    if (quiet > 30 * 60000 && !landed(s) && s.status !== "cancelled") {
      text($("stale"), "No news from the sharer's phone for " + duration(quiet / 60000) + ". Times may have changed since.");
      $("stale").hidden = false;
    } else {
      $("stale").hidden = true;
    }
    if (meta && num(meta.expiresAt)) {
      text($("ends"), "This page ends " + fmt(meta.expiresAt, null, { weekday: "short", hour: "numeric", minute: "2-digit" }) + ".");
      $("ends").hidden = false;
    }
  }

  function failedLoad() {
    failed = true;
    if (summary) render();
    else message("Couldn't load the flight. Trying again every minute.", true);
  }

  async function load() {
    if (stopped) return;
    lastLoad = Date.now();
    var r, j, s;
    try {
      r = await fetch(path + "/data", { cache: "no-store", credentials: "omit", headers: { accept: "application/json" } });
    } catch (e) { return failedLoad(); }
    if (r.status === 404) return finish("This live page has ended: the flight has landed, or sharing was stopped.", false);
    if (!r.ok) return failedLoad();
    try { j = await r.json(); } catch (e) { return failedLoad(); }
    try {
      var box = bytes(j.blob);
      var aad = new TextEncoder().encode("contrail-share-v1:" + id);
      var plain = await crypto.subtle.decrypt({ name: "AES-GCM", iv: box.slice(0, 12), additionalData: aad }, key, box.slice(12));
      s = JSON.parse(new TextDecoder().decode(plain));
      if (!s || s.v !== 1 || !s.dep || !s.arr) throw new Error("format");
    } catch (e) {
      return finish("This link doesn't open the page. Ask for the full link again.", true);
    }
    summary = s;
    meta = j;
    failed = false;
    $("msg").hidden = true;
    render();
  }

  async function start() {
    if (!id) return finish("This isn't a Contrail live page link.", true);
    var raw = location.hash.slice(1), kb = null;
    try { kb = raw ? bytes(raw) : null; } catch (e) { kb = null; }
    if (!kb || kb.length !== 32) return finish("This link is missing its key. Ask for the full link: it ends with # and a long code.", true);
    if (!window.crypto || !crypto.subtle) return finish("This browser can't open encrypted pages. Try a current Safari, Chrome, Firefox or Edge.", true);
    try { key = await crypto.subtle.importKey("raw", kb, "AES-GCM", false, ["decrypt"]); }
    catch (e) { return finish("This browser can't open encrypted pages. Try a current Safari, Chrome, Firefox or Edge.", true); }
    await load();
    if (stopped) return;
    timers.push(setInterval(function () { if (!document.hidden) load(); }, REFRESH_MS));
    // Between loads the countdown, the "ago" labels and the estimated plane move on by themselves.
    timers.push(setInterval(function () { if (summary && !stopped && !document.hidden) render(); }, 15000));
    document.addEventListener("visibilitychange", function () {
      if (!document.hidden && !stopped && Date.now() - lastLoad >= REFRESH_MS) load();
    });
    var resizing = 0;
    window.addEventListener("resize", function () {
      clearTimeout(resizing);
      resizing = setTimeout(function () { if (summary && !stopped) drawMap(); }, 150);
    });
    if (window.matchMedia) {
      var scheme = window.matchMedia("(prefers-color-scheme: dark)");
      if (scheme.addEventListener) scheme.addEventListener("change", function () { if (summary && !stopped) drawMap(); });
    }
    window.addEventListener("hashchange", function () { location.reload(); });
  }

  start();
})();
`;
function sideHTML(id, title, belt) {
  const beltHTML = belt ? `<div hidden><dt>Belt</dt><dd data-f="belt"></dd></div>` : "";
  return `<div class="side" id="${id}"><h2>${title}</h2><div class="kind" data-f="kind"></div><div class="big" data-f="time"></div><div class="was" data-f="was" hidden></div><div class="muted" data-f="date"></div><dl><div><dt>Terminal</dt><dd data-f="terminal"></dd></div><div><dt>Gate</dt><dd data-f="gate"></dd></div>${beltHTML}</dl></div>`;
}
var pageHTML = `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<meta name="robots" content="noindex, nofollow">
<meta name="referrer" content="no-referrer">
<meta name="color-scheme" content="light dark">
<meta name="theme-color" content="#EEF1F5" media="(prefers-color-scheme: light)">
<meta name="theme-color" content="#070B12" media="(prefers-color-scheme: dark)">
<title>Live flight \xB7 Contrail</title>
<link rel="icon" href="data:,">
<style>${CSS}</style>
</head>
<body>
<main>
<header class="top"><span class="mark">contrail</span><span class="live">Live flight</span></header>
<section class="card msg" id="msg"><p id="msgText">Loading the flight\u2026</p></section>
<section class="card" id="flight" hidden>
<div class="head"><span class="badge" id="code" aria-hidden="true"></span><div class="title"><h1 id="number"></h1><p class="muted" id="airline"></p></div><span class="pill" id="status"></span></div>
<div class="route"><div class="end"><div class="iata" id="fromCode"></div><div class="muted" id="fromCity"></div></div><div class="track" id="track" aria-hidden="true"><div class="track-flown"></div><svg class="plane" viewBox="0 0 24 24"><path d="M12 1.5c.8 0 1.3.9 1.3 2.2v5.2l8.2 4.6v2.1l-8.2-2.4v5l2.4 1.8v1.6L12 20.7l-3.7.9V20l2.4-1.8v-5l-8.2 2.4v-2.1l8.2-4.6V3.7c0-1.3.5-2.2 1.3-2.2z"/></svg></div><div class="end right"><div class="iata" id="toCode"></div><div class="muted" id="toCity"></div></div></div>
<p class="delay" id="delay"></p>
<p class="count" id="count" hidden></p>
<div class="times">${sideHTML("dep", "Departure", false)}${sideHTML("arr", "Arrival", true)}</div>
<div class="eta" id="eta" hidden><p>Landing estimate <strong id="etaTime"></strong></p><p class="muted" id="etaWhy"></p></div>
<div class="pos" id="pos" hidden><h2>Position</h2><p id="posText"></p></div>
</section>
<section class="card" id="mapCard" hidden>
<h2>Map</h2>
<div class="mapwrap" id="mapWrap"><canvas id="map" role="img" aria-label="Map of the route"></canvas></div>
<ul class="legend"><li id="lgFlown" hidden><span class="sw flown"></span>Flown</li><li id="lgPlan" hidden><span class="sw plan"></span>Still to fly</li><li id="lgLive" hidden><span class="sw dot"></span>Live position</li><li id="lgEst" hidden><span class="sw dot est"></span>Estimated position</li></ul>
<p class="muted note" id="mapNote"></p>
</section>
<p class="stale err" id="stale" hidden></p>
<footer>
<p id="updated" hidden></p>
<p class="muted">This page checks for news every minute.</p>
<p class="muted" id="ends" hidden></p>
<p class="muted">Encrypted on the sharer's device. The server that hosts this page can't read it.</p>
<p class="muted">Map: Natural Earth.</p>
</footer>
</main>
<script>${JS}</script>
</body>
</html>
`;
async function sha256Base64(text) {
  const d = new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text)));
  let s = "";
  for (const x of d) s += String.fromCharCode(x);
  return btoa(s);
}
var csp = null;
function contentSecurityPolicy() {
  csp ??= (async () => [
    "default-src 'none'",
    `script-src 'sha256-${await sha256Base64(JS)}'`,
    `style-src 'sha256-${await sha256Base64(CSS)}'`,
    "connect-src 'self'",
    "img-src data:",
    "base-uri 'none'",
    "form-action 'none'",
    "frame-ancestors 'none'"
  ].join("; "))();
  return csp;
}
async function pageHeaders() {
  return {
    "content-type": "text/html; charset=utf-8",
    "content-security-policy": await contentSecurityPolicy(),
    "cache-control": "no-store",
    "referrer-policy": "no-referrer",
    "x-content-type-options": "nosniff",
    "x-frame-options": "DENY",
    "cross-origin-opener-policy": "same-origin",
    "cross-origin-resource-policy": "same-origin",
    "permissions-policy": "camera=(), microphone=(), geolocation=()",
    "x-robots-tag": "noindex, nofollow"
  };
}

// src/share.ts
var SHARE_ID = /^[A-Za-z0-9_-]{22}$/;
var MAX_SHARE_BLOB = 8192;
var SHARE_GRACE_SECONDS = 6 * 3600;
var SHARE_MAX_AHEAD_SECONDS = 30 * 86400;
var MAX_ACTIVE_SHARES = 500;
var SHARE_HEADERS = { "cross-origin-resource-policy": "same-origin", "x-robots-tag": "noindex, nofollow" };
async function putShare(env, sid, owner, body, ip, now) {
  if (!SHARE_ID.test(sid)) throw new HttpError(404, "not_found");
  const { blob, arrival } = body;
  if (typeof arrival !== "number" || !Number.isInteger(arrival)) throw new HttpError(400, "bad_arrival");
  const expires = arrival + SHARE_GRACE_SECONDS;
  if (expires <= now) throw new HttpError(410, "share_ended");
  if (arrival > now + SHARE_MAX_AHEAD_SECONDS) throw new HttpError(400, "bad_arrival");
  if (typeof blob !== "string" || blob.length === 0 || blob.length > MAX_SHARE_BLOB) throw new HttpError(400, "bad_blob");
  const bytes = fromBase64(blob);
  if (!bytes || bytes.length < 28) throw new HttpError(400, "bad_blob");
  const existing = await env.DB.prepare("SELECT owner, expires_at FROM shares WHERE sid = ?1").bind(sid).first();
  if (existing && existing.owner !== owner) throw new HttpError(403, "not_owner");
  if (!existing || existing.expires_at <= now) {
    await check(env.DB, `share:${ip}`, limits(env).sharesPerHour, 3600, now);
    const active = await env.DB.prepare("SELECT COUNT(*) AS n FROM shares WHERE expires_at > ?1").bind(now).first();
    if ((active?.n ?? 0) >= MAX_ACTIVE_SHARES) throw new HttpError(503, "too_many_shares");
  }
  const updated = Date.now();
  const row = await env.DB.prepare(
    `INSERT INTO shares (sid, owner, blob, updated_at, expires_at) VALUES (?1, ?2, ?3, ?4, ?5)
     ON CONFLICT (sid) DO UPDATE SET blob = excluded.blob, updated_at = excluded.updated_at, expires_at = excluded.expires_at
     WHERE shares.owner = excluded.owner
     RETURNING updated_at, expires_at`
  ).bind(sid, owner, blob, updated, expires).first();
  if (!row) throw new HttpError(403, "not_owner");
  return json({ id: sid, updatedAt: row.updated_at, expiresAt: row.expires_at * 1e3 });
}
async function deleteShare(env, sid, owner) {
  if (!SHARE_ID.test(sid)) throw new HttpError(404, "not_found");
  const r = await env.DB.prepare("DELETE FROM shares WHERE sid = ?1 AND owner = ?2").bind(sid, owner).run();
  return json({ deleted: (r.meta.changes ?? 0) > 0 });
}
async function handleShareRead(req, env, url, now) {
  if (req.method !== "GET" && req.method !== "HEAD") throw new HttpError(405, "method_not_allowed");
  const asset = handleMapAsset(req, url);
  if (asset) return asset;
  const m = /^\/s\/([^/]+)(\/data)?\/?$/.exec(url.pathname);
  if (!m || !SHARE_ID.test(m[1])) throw new HttpError(404, "not_found");
  if (!m[2]) {
    return new Response(req.method === "HEAD" ? null : pageHTML, { headers: await pageHeaders() });
  }
  const row = await env.DB.prepare("SELECT blob, updated_at, expires_at FROM shares WHERE sid = ?1 AND expires_at > ?2").bind(m[1], now).first();
  if (!row) throw new HttpError(404, "share_not_found");
  return json({ v: 1, blob: row.blob, updatedAt: row.updated_at, expiresAt: row.expires_at * 1e3 }, 200, SHARE_HEADERS);
}

// src/api.ts
var MAX_BLOB = 1e6;
var MAX_BODY = MAX_BLOB + 4096;
var SMALL_BODY3 = 16384;
var API_VERSION = 1;
function features(env) {
  const domain = env.EMAIL_DOMAIN?.trim().toLowerCase() || null;
  return {
    sync: true,
    watch: Boolean(env.AERODATABOX_KEY || env.KEY_WRAP_SECRET),
    // The server has no key of its own: a device must share its AeroDataBox key for checks to run.
    watchNeedsKey: !env.AERODATABOX_KEY && Boolean(env.KEY_WRAP_SECRET),
    email: Boolean(domain),
    // Live pages (/s/<id>): always on, no setup.
    share: true,
    // Flight feed: on once the FEED_SECRET secret is set (see README.md, "Flight feed").
    ...socialFeatures(env),
    ...activityFeatures(env)
  };
}
async function handleFetch(req, env, ctx) {
  try {
    const url = new URL(req.url);
    const isPage = url.pathname.startsWith("/s/");
    const isPhoto = url.pathname.startsWith("/ph/");
    checkCors(req, isPage || isPhoto);
    const now = Math.floor(Date.now() / 1e3);
    const lim = limits(env);
    if (isPhoto) return await handlePhotoRead(req, env, url, clientIP(req), now, ctx);
    const isInfo = url.pathname === "/v1/info" && req.method === "GET";
    const isHelper = url.pathname.startsWith("/v1/jobs/") || url.pathname.startsWith("/v1/mod/");
    const isEarly = url.pathname === "/v1/early" || url.pathname.startsWith("/v1/early/");
    const isDevice = url.pathname.startsWith("/v1/") && !isInfo && !isHelper && !isEarly;
    if (!isDevice) await minuteLimit(env.DB, env.IP_LIMITER, `ip:${clientIP(req)}`, lim.ipPerMinute, now);
    if (isInfo) {
      const domain = env.EMAIL_DOMAIN?.trim().toLowerCase() || null;
      return json({ api: API_VERSION, features: features(env), email: domain ? { local: env.EMAIL_LOCAL?.trim() || "trips", domain } : null });
    }
    if (isPage) return await handleShareRead(req, env, url, now);
    if (!url.pathname.startsWith("/v1/")) throw new HttpError(404, "not_found");
    if (isEarly) return await handleEarly(req, env, url, now);
    if (url.pathname.startsWith("/v1/jobs/")) {
      if (!env.FEED_SECRET || !env.JOBS_TOKEN) throw new HttpError(404, "not_found");
      if (!await bearerMatches(req, env.JOBS_TOKEN)) throw new HttpError(401, "unauthorized");
      return await handleJobs(req, env, url, now);
    }
    if (url.pathname.startsWith("/v1/mod/")) {
      if (!env.FEED_SECRET || !env.MOD_TOKEN) throw new HttpError(404, "not_found");
      if (!await bearerMatches(req, env.MOD_TOKEN)) throw new HttpError(401, "unauthorized");
      return await handleMod(req, env, url);
    }
    const id = await authId(req);
    await minuteLimits(env.DB, now, [
      [env.IP_LIMITER, `ip:${clientIP(req)}`, lim.ipPerMinute],
      [env.KEY_LIMITER, `id:${id}`, lim.keyPerMinute]
    ]);
    if (url.pathname.startsWith("/v1/social/")) return afterSocialRequest(env, req, ctx, await handleSocial(req, env, url, id, clientIP(req), now, ctx));
    const share = /^\/v1\/share\/([^/]+)$/.exec(url.pathname);
    if (share) {
      if (req.method === "PUT") return await putShare(env, share[1], id, await readJSON(req, SMALL_BODY3), clientIP(req), now);
      if (req.method === "DELETE") return await deleteShare(env, share[1], id);
      throw new HttpError(405, "method_not_allowed");
    }
    const route = `${req.method} ${url.pathname}`;
    switch (route) {
      case "GET /v1/sync":
        return await getSync(env, id);
      case "PUT /v1/sync":
        return await putSync(env, id, await readJSON(req, MAX_BODY));
      case "DELETE /v1/data":
        return await deleteAll(env, id);
      case "PUT /v1/watch":
        return await putWatch(env, id, await readJSON(req, SMALL_BODY3), now);
      case "PUT /v1/provider-key":
        return await putProviderKey(env, id, await readJSON(req, SMALL_BODY3));
      case "DELETE /v1/provider-key":
        return await deleteProviderKey(env, id);
      case "GET /v1/feed":
        return await getFeed(env, id, url);
      case "PUT /v1/inbox":
        return await putInbox(env, id, await readJSON(req, SMALL_BODY3), clientIP(req), now);
      case "GET /v1/inbox":
        return await getInbox(env, id);
      case "POST /v1/inbox/ack":
        return await ackInbox(env, id, await readJSON(req, SMALL_BODY3));
      default:
        throw new HttpError(404, "not_found");
    }
  } catch (e) {
    if (e instanceof HttpError) return errorResponse(e);
    return json({ error: "server_error" }, 500);
  }
}
async function getSync(env, id) {
  const row = await env.DB.prepare("SELECT version, updated_at, blob FROM sync_docs WHERE id = ?1").bind(id).first();
  if (!row) return json({ version: 0, updatedAt: null, blob: null });
  return json({ version: row.version, updatedAt: row.updated_at, blob: row.blob });
}
async function putSync(env, id, body) {
  const { baseVersion, blob } = body;
  if (typeof baseVersion !== "number" || !Number.isInteger(baseVersion) || baseVersion < 0) throw new HttpError(400, "bad_version");
  if (typeof blob !== "string" || blob.length === 0 || blob.length > MAX_BLOB) throw new HttpError(400, "bad_blob");
  const bytes = fromBase64(blob);
  if (!bytes || bytes.length < 28) throw new HttpError(400, "bad_blob");
  const now = Date.now();
  const row = baseVersion === 0 ? await env.DB.prepare("INSERT INTO sync_docs (id, version, updated_at, blob) VALUES (?1, 1, ?2, ?3) ON CONFLICT (id) DO NOTHING RETURNING version, updated_at").bind(id, now, blob).first() : await env.DB.prepare("UPDATE sync_docs SET version = version + 1, updated_at = ?2, blob = ?3 WHERE id = ?1 AND version = ?4 RETURNING version, updated_at").bind(id, now, blob, baseVersion).first();
  if (row) return json({ version: row.version, updatedAt: row.updated_at });
  const current2 = await env.DB.prepare("SELECT version, updated_at, blob FROM sync_docs WHERE id = ?1").bind(id).first();
  return json({ error: "conflict", version: current2?.version ?? 0, updatedAt: current2?.updated_at ?? null, blob: current2?.blob ?? null }, 409);
}
async function deleteAll(env, id) {
  await env.DB.batch([
    env.DB.prepare("DELETE FROM sync_docs WHERE id = ?1").bind(id),
    env.DB.prepare("DELETE FROM watches WHERE id = ?1").bind(id),
    env.DB.prepare("DELETE FROM provider_keys WHERE id = ?1").bind(id),
    env.DB.prepare("DELETE FROM inbox_items WHERE id = ?1").bind(id),
    env.DB.prepare("DELETE FROM inboxes WHERE id = ?1").bind(id)
  ]);
  return json({ deleted: true });
}
async function putWatch(env, id, body, now) {
  if (!features(env).watch) throw new HttpError(501, "watch_disabled");
  const list2 = validateWatches(body.flights, now);
  if (!list2) throw new HttpError(400, "bad_flights");
  const stmts = [env.DB.prepare("DELETE FROM watches WHERE id = ?1").bind(id)];
  for (const w of list2) {
    stmts.push(env.DB.prepare("INSERT INTO watches (id, fkey, dep, arr) VALUES (?1, ?2, ?3, ?4)").bind(id, w.key, w.dep, w.arr));
    stmts.push(
      env.DB.prepare(
        "INSERT INTO statuses (fkey, dep, arr, next_poll) VALUES (?1, ?2, ?3, ?4) ON CONFLICT (fkey) DO UPDATE SET dep = excluded.dep, arr = excluded.arr"
      ).bind(w.key, w.dep, w.arr, now)
    );
  }
  await env.DB.batch(stmts);
  return json({ watching: list2.map((w) => w.key) });
}
async function putProviderKey(env, id, body) {
  if (!env.KEY_WRAP_SECRET) throw new HttpError(501, "key_sharing_disabled");
  const key = body.key;
  if (typeof key !== "string" || !/^[A-Za-z0-9_-]{10,100}$/.test(key)) throw new HttpError(400, "bad_key");
  const wrapped = await wrapSecret(env.KEY_WRAP_SECRET, key, id);
  await env.DB.prepare("INSERT INTO provider_keys (id, wrapped) VALUES (?1, ?2) ON CONFLICT (id) DO UPDATE SET wrapped = excluded.wrapped").bind(id, wrapped).run();
  return json({ stored: true });
}
async function deleteProviderKey(env, id) {
  await env.DB.prepare("DELETE FROM provider_keys WHERE id = ?1").bind(id).run();
  return json({ deleted: true });
}
async function getFeed(env, id, url) {
  const sinceRaw = Number(url.searchParams.get("since") ?? "0");
  const since = Number.isFinite(sinceRaw) && sinceRaw > 0 ? Math.floor(sinceRaw) : 0;
  const [sync, inbox, statuses] = await env.DB.batch([
    env.DB.prepare("SELECT version, updated_at FROM sync_docs WHERE id = ?1").bind(id),
    env.DB.prepare("SELECT COUNT(*) AS n FROM inbox_items WHERE id = ?1").bind(id),
    env.DB.prepare(
      "SELECT s.fkey, s.fetched_at, s.changed_at, s.data FROM watches w JOIN statuses s ON s.fkey = w.fkey WHERE w.id = ?1 AND s.data IS NOT NULL AND s.fetched_at > ?2"
    ).bind(id, since)
  ]);
  const s = sync.results[0];
  return json({
    now: Date.now(),
    sync: s ? { version: s.version, updatedAt: s.updated_at } : null,
    inbox: inbox.results[0]?.n ?? 0,
    statuses: statuses.results.map((r) => ({
      key: r.fkey,
      fetchedAt: r.fetched_at,
      changedAt: r.changed_at,
      data: r.data
    }))
  });
}
async function putInbox(env, id, body, ip, now) {
  if (!features(env).email) throw new HttpError(501, "email_disabled");
  await check(env.DB, `inbox:${ip}`, limits(env).inboxPerHour, 3600, now);
  const { code, publicKey } = body;
  if (typeof code !== "string" || !/^[a-z2-7]{12}$/.test(code)) throw new HttpError(400, "bad_code");
  const pub = typeof publicKey === "string" ? fromBase64(publicKey) : null;
  if (!pub || pub.length !== 32) throw new HttpError(400, "bad_public_key");
  await env.DB.batch([
    env.DB.prepare("DELETE FROM inboxes WHERE id = ?1 AND code <> ?2").bind(id, code),
    env.DB.prepare(
      "INSERT INTO inboxes (code, id, public_key, created_at) VALUES (?1, ?2, ?3, ?4) ON CONFLICT (code) DO UPDATE SET public_key = excluded.public_key WHERE inboxes.id = excluded.id"
    ).bind(code, id, publicKey, Date.now())
  ]);
  const owner = await env.DB.prepare("SELECT id FROM inboxes WHERE code = ?1").bind(code).first();
  if (owner?.id !== id) throw new HttpError(409, "code_taken");
  const local = env.EMAIL_LOCAL?.trim() || "trips";
  return json({ address: `${local}+${code}@${env.EMAIL_DOMAIN.trim().toLowerCase()}` });
}
async function getInbox(env, id) {
  const rows = await env.DB.prepare("SELECT item_id, received_at, box FROM inbox_items WHERE id = ?1 ORDER BY received_at LIMIT 50").bind(id).all();
  return json({ items: rows.results.map((r) => ({ id: r.item_id, receivedAt: r.received_at, box: JSON.parse(r.box) })) });
}
async function ackInbox(env, id, body) {
  const ids = body.ids;
  if (!Array.isArray(ids) || ids.length > 50 || !ids.every((x) => typeof x === "string" && /^[0-9a-f-]{36}$/.test(x))) throw new HttpError(400, "bad_ids");
  if (ids.length) await env.DB.batch(ids.map((x) => env.DB.prepare("DELETE FROM inbox_items WHERE id = ?1 AND item_id = ?2").bind(id, x)));
  return json({ deleted: ids.length });
}

// ../../../home/claude/wt-scale/backend/node_modules/postal-mime/dist/esm/decode-strings.js
var textEncoder = new TextEncoder();
var isWsp = (c) => c === 32 || c === 9;
var base64Chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
var base64Lookup = new Uint8Array(256);
for (let i = 0; i < base64Chars.length; i++) {
  base64Lookup[base64Chars.charCodeAt(i)] = i;
}
function decodeBase64(base64) {
  let len = base64.length;
  while (len > 0 && base64.charAt(len - 1) === "=") {
    len--;
  }
  if (len % 4 === 1) {
    len--;
  }
  const remainder = len % 4;
  const bufferLength = Math.floor(len / 4) * 3 + (remainder ? remainder - 1 : 0);
  const arrayBuffer = new ArrayBuffer(bufferLength);
  const bytes = new Uint8Array(arrayBuffer);
  let p = 0;
  for (let i = 0; i < len; i += 4) {
    let encoded1 = base64Lookup[base64.charCodeAt(i)];
    let encoded2 = base64Lookup[base64.charCodeAt(i + 1)];
    let encoded3 = base64Lookup[base64.charCodeAt(i + 2)];
    let encoded4 = base64Lookup[base64.charCodeAt(i + 3)];
    bytes[p++] = encoded1 << 2 | encoded2 >> 4;
    if (p < bufferLength) {
      bytes[p++] = (encoded2 & 15) << 4 | encoded3 >> 2;
    }
    if (p < bufferLength) {
      bytes[p++] = (encoded3 & 3) << 6 | encoded4 & 63;
    }
  }
  return arrayBuffer;
}
var charsetAliases = /* @__PURE__ */ new Map([
  // Hebrew. The logical and explicit ordering variants share the iso-8859-8 index.
  ["iso88598i", "iso-8859-8"],
  ["iso88598e", "iso-8859-8"],
  // Japanese. WHATWG shift_jis is the Windows-31J index, so cp932 text decodes
  // identically, including the NEC and IBM extension rows.
  ["shiftjis", "shift_jis"],
  ["windows31j", "shift_jis"],
  ["mskanji", "shift_jis"],
  ["eucjp", "euc-jp"],
  // ISO-2022-JP, including the -1 / -2 supersets. Escape sequences outside plain
  // ISO-2022-JP (JIS X 0212, the non-Japanese G2 sets, and the SO/SI katakana shifts
  // cp50222 uses) decode to replacement characters, but the Japanese text around them
  // still comes out right.
  ["iso2022jp", "iso-2022-jp"],
  ["iso2022jp1", "iso-2022-jp"],
  ["iso2022jp2", "iso-2022-jp"],
  ["junet", "iso-2022-jp"],
  // Korean. The WHATWG euc-kr index is the extended cp949 / UHC index.
  ["euckr", "euc-kr"],
  ["uhc", "euc-kr"],
  // Thai.
  ["tis620", "windows-874"]
]);
var codePageAliases = /* @__PURE__ */ new Map([
  ["932", "shift_jis"],
  ["936", "gbk"],
  ["949", "euc-kr"],
  ["950", "big5"],
  ["874", "windows-874"],
  // Microsoft's EUC-JP and ISO-2022-JP variants. euc-jp and iso-2022-jp cover
  // everything they can express.
  ["51932", "euc-jp"],
  ["50220", "iso-2022-jp"],
  ["50221", "iso-2022-jp"],
  ["50222", "iso-2022-jp"]
]);
var codePagePattern = /^(?:cp|windows|ms|ibm)(\d+)$/;
function normalizeCharset(charset) {
  return charset.replace(/^(?:x-ms-|x-|cs)/, "").replace(/[\s._-]+/g, "");
}
var ENCODING_LABELS = new Set([
  // UTF-8
  "unicode-1-1-utf-8 unicode11utf8 unicode20utf8 utf-8 utf8 x-unicode20utf8",
  // IBM866
  "866 cp866 csibm866 ibm866",
  // ISO-8859-2
  "csisolatin2 iso-8859-2 iso-ir-101 iso8859-2 iso88592 iso_8859-2 iso_8859-2:1987 l2 latin2",
  // ISO-8859-3
  "csisolatin3 iso-8859-3 iso-ir-109 iso8859-3 iso88593 iso_8859-3 iso_8859-3:1988 l3 latin3",
  // ISO-8859-4
  "csisolatin4 iso-8859-4 iso-ir-110 iso8859-4 iso88594 iso_8859-4 iso_8859-4:1988 l4 latin4",
  // ISO-8859-5
  "csisolatincyrillic cyrillic iso-8859-5 iso-ir-144 iso8859-5 iso88595 iso_8859-5 iso_8859-5:1988",
  // ISO-8859-6
  "arabic asmo-708 csiso88596e csiso88596i csisolatinarabic ecma-114 iso-8859-6 iso-8859-6-e",
  "iso-8859-6-i iso-ir-127 iso8859-6 iso88596 iso_8859-6 iso_8859-6:1987",
  // ISO-8859-7
  "csisolatingreek ecma-118 elot_928 greek greek8 iso-8859-7 iso-ir-126 iso8859-7 iso88597 iso_8859-7",
  "iso_8859-7:1987 sun_eu_greek",
  // ISO-8859-8
  "csiso88598e csisolatinhebrew hebrew iso-8859-8 iso-8859-8-e iso-ir-138 iso8859-8 iso88598 iso_8859-8",
  "iso_8859-8:1988 visual",
  // ISO-8859-8-I
  "csiso88598i iso-8859-8-i logical",
  // ISO-8859-10
  "csisolatin6 iso-8859-10 iso-ir-157 iso8859-10 iso885910 l6 latin6",
  // ISO-8859-13
  "iso-8859-13 iso8859-13 iso885913",
  // ISO-8859-14
  "iso-8859-14 iso8859-14 iso885914",
  // ISO-8859-15
  "csisolatin9 iso-8859-15 iso8859-15 iso885915 iso_8859-15 l9",
  // ISO-8859-16
  "iso-8859-16",
  // KOI8-R
  "cskoi8r koi koi8 koi8-r koi8_r",
  // KOI8-U
  "koi8-ru koi8-u",
  // macintosh
  "csmacintosh mac macintosh x-mac-roman",
  // windows-874
  "dos-874 iso-8859-11 iso8859-11 iso885911 tis-620 windows-874",
  // windows-1250
  "cp1250 windows-1250 x-cp1250",
  // windows-1251
  "cp1251 windows-1251 x-cp1251",
  // windows-1252
  "ansi_x3.4-1968 ascii cp1252 cp819 csisolatin1 ibm819 iso-8859-1 iso-ir-100 iso8859-1 iso88591",
  "iso_8859-1 iso_8859-1:1987 l1 latin1 us-ascii windows-1252 x-cp1252",
  // windows-1253
  "cp1253 windows-1253 x-cp1253",
  // windows-1254
  "cp1254 csisolatin5 iso-8859-9 iso-ir-148 iso8859-9 iso88599 iso_8859-9 iso_8859-9:1989 l5 latin5",
  "windows-1254 x-cp1254",
  // windows-1255
  "cp1255 windows-1255 x-cp1255",
  // windows-1256
  "cp1256 windows-1256 x-cp1256",
  // windows-1257
  "cp1257 windows-1257 x-cp1257",
  // windows-1258
  "cp1258 windows-1258 x-cp1258",
  // x-mac-cyrillic
  "x-mac-cyrillic x-mac-ukrainian",
  // GBK
  "chinese csgb2312 csiso58gb231280 gb2312 gb_2312 gb_2312-80 gbk iso-ir-58 x-gbk",
  // gb18030
  "gb18030",
  // Big5
  "big5 big5-hkscs cn-big5 csbig5 x-x-big5",
  // EUC-JP
  "cseucpkdfmtjapanese euc-jp x-euc-jp",
  // ISO-2022-JP
  "csiso2022jp iso-2022-jp",
  // Shift_JIS
  "csshiftjis ms932 ms_kanji shift-jis shift_jis sjis windows-31j x-sjis",
  // EUC-KR
  "cseuckr csksc56011987 euc-kr iso-ir-149 korean ks_c_5601-1987 ks_c_5601-1989 ksc5601 ksc_5601",
  "windows-949",
  // replacement
  "csiso2022kr hz-gb-2312 iso-2022-cn iso-2022-cn-ext iso-2022-kr replacement",
  // x-user-defined
  "x-user-defined"
].join(" ").split(" "));
var REPLACEMENT_LABELS = /* @__PURE__ */ new Set([
  "csiso2022kr",
  "hz-gb-2312",
  "iso-2022-cn",
  "iso-2022-cn-ext",
  "iso-2022-kr",
  "replacement"
]);
var replacementDecoder = {
  encoding: "replacement",
  decode: (input) => input && input.byteLength ? "\uFFFD" : ""
};
var UTF16_LABELS = /* @__PURE__ */ new Map([
  ["utf-16", "utf-16"],
  ["utf16", "utf-16"],
  ["utf_16", "utf-16"],
  ["utf-16le", "utf-16le"],
  ["utf-16be", "utf-16be"]
]);
function resolveLabel(charset) {
  charset = (charset || "utf8").trim().toLowerCase();
  if (ENCODING_LABELS.has(charset)) {
    return charset;
  }
  const utf16 = UTF16_LABELS.get(charset);
  if (utf16) {
    return utf16;
  }
  const normalized = normalizeCharset(charset);
  const codePage = normalized.match(codePagePattern);
  const alias = codePage && codePageAliases.get(codePage[1]) || charsetAliases.get(normalized) || normalized;
  return ENCODING_LABELS.has(alias) ? alias : null;
}
var decoders = /* @__PURE__ */ new Map();
function tryDecoder(label) {
  if (REPLACEMENT_LABELS.has(label)) {
    return replacementDecoder;
  }
  let decoder = decoders.get(label);
  if (decoder === void 0) {
    decoder = null;
    try {
      decoder = new TextDecoder(label);
    } catch {
    }
    decoders.set(label, decoder);
  }
  return decoder;
}
var utf8Decoder = new TextDecoder();
function findDecoder(charset) {
  const label = resolveLabel(charset);
  return label ? tryDecoder(label) : null;
}
function getDecoder(charset) {
  return findDecoder(charset) || tryDecoder("windows-1252") || utf8Decoder;
}
var UTF16_ENCODINGS = /* @__PURE__ */ new Set(["utf-16le", "utf-16be"]);
var UTF16_UNORDERED_LABELS = /* @__PURE__ */ new Set(["utf-16"]);
function bomByteOrder(bytes) {
  if (bytes[0] === 254 && bytes[1] === 255) {
    return "utf-16be";
  }
  if (bytes[0] === 255 && bytes[1] === 254) {
    return "utf-16le";
  }
  return null;
}
function isUtf8(bytes) {
  for (let i = 0; i < bytes.length; ) {
    const lead = bytes[i];
    if (lead < 128) {
      i++;
      continue;
    }
    let count2;
    if (lead >= 194 && lead <= 223) {
      count2 = 1;
    } else if (lead >= 224 && lead <= 239) {
      count2 = 2;
    } else if (lead >= 240 && lead <= 244) {
      count2 = 3;
    } else {
      return false;
    }
    if (i + count2 >= bytes.length) {
      return false;
    }
    const second = bytes[i + 1];
    const min = lead === 224 ? 160 : lead === 240 ? 144 : 128;
    const max = lead === 237 ? 159 : lead === 244 ? 143 : 191;
    if (second < min || second > max) {
      return false;
    }
    for (let k = 2; k <= count2; k++) {
      if ((bytes[i + k] & 192) !== 128) {
        return false;
      }
    }
    i += count2 + 1;
  }
  return true;
}
function decodeUtf8OrWindows1252(bytes, utf8 = utf8Decoder) {
  const view = bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes);
  return isUtf8(view) ? utf8.decode(view) : getDecoder("windows-1252").decode(view);
}
function decodeCharset(bytes, charset) {
  const view = bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes);
  const label = resolveLabel(charset);
  let decoder = label ? tryDecoder(label) : null;
  if (label && UTF16_UNORDERED_LABELS.has(label)) {
    const order = bomByteOrder(view);
    decoder = order && tryDecoder(order) || decoder;
  }
  return decoder ? decoder.decode(view) : decodeUtf8OrWindows1252(view);
}
var META_PRESCAN_BYTES = 1024;
var CHARSET_ATTRIBUTE = /charset\s*=\s*["']?\s*([^\s"';>]+)/;
function sniffHtmlCharset(bytes) {
  const head = utf8Decoder.decode(bytes.subarray(0, META_PRESCAN_BYTES)).toLowerCase();
  let pos = 0;
  while ((pos = head.indexOf("<meta", pos)) >= 0) {
    let end = head.indexOf(">", pos);
    if (end < 0) {
      end = head.length;
    }
    const match2 = CHARSET_ATTRIBUTE.exec(head.slice(pos, end));
    if (match2) {
      return match2[1];
    }
    pos = end;
  }
  return null;
}
function decodeText(bytes, charset, html) {
  const view = new Uint8Array(bytes);
  if (charset) {
    return decodeCharset(view, charset);
  }
  const sniffed = html ? sniffHtmlCharset(view) : null;
  const decoder = sniffed ? findDecoder(sniffed) : null;
  if (!decoder || UTF16_ENCODINGS.has(decoder.encoding)) {
    return decodeUtf8OrWindows1252(view);
  }
  return (decoder.encoding === "x-user-defined" ? getDecoder("windows-1252") : decoder).decode(view);
}
async function blobToArrayBuffer(blob) {
  if ("arrayBuffer" in blob) {
    return await blob.arrayBuffer();
  }
  const fr = new FileReader();
  return new Promise((resolve, reject) => {
    fr.onload = () => {
      resolve(fr.result);
    };
    fr.onerror = () => {
      reject(fr.error);
    };
    fr.readAsArrayBuffer(blob);
  });
}
function hexNibble(c) {
  if (c >= 48 && c <= 57) {
    return c - 48;
  }
  if (c >= 97 && c <= 102) {
    return c - 97 + 10;
  }
  if (c >= 65 && c <= 70) {
    return c - 65 + 10;
  }
  return -1;
}
function foldLineBreaks(str) {
  return str.replace(/[\r\n]+/g, " ");
}
function decodeWord(charset, encoding, str) {
  let splitPos = charset.indexOf("*");
  if (splitPos >= 0) {
    charset = charset.slice(0, splitPos);
  }
  encoding = encoding.toUpperCase();
  let byteStr;
  if (encoding === "Q") {
    str = str.replace(/=\s+([0-9a-fA-F])/g, "=$1").replace(/[_\s]/g, " ");
    let buf = textEncoder.encode(str);
    let encodedBytes = [];
    for (let i = 0, len = buf.length; i < len; i++) {
      let c = buf[i];
      if (i <= len - 2 && c === 61) {
        let high = hexNibble(buf[i + 1]);
        let low = hexNibble(buf[i + 2]);
        if (high >= 0 && low >= 0) {
          encodedBytes.push(high << 4 | low);
          i += 2;
          continue;
        }
      }
      encodedBytes.push(c);
    }
    byteStr = new ArrayBuffer(encodedBytes.length);
    let dataView = new DataView(byteStr);
    for (let i = 0, len = encodedBytes.length; i < len; i++) {
      dataView.setUint8(i, encodedBytes[i]);
    }
  } else if (encoding === "B") {
    byteStr = decodeBase64(str.replace(/[^a-zA-Z0-9\+\/=]+/g, ""));
  } else {
    byteStr = textEncoder.encode(str);
  }
  return foldLineBreaks(decodeCharset(byteStr, charset));
}
var ENCODED_WORD_PATTERN = "=\\?([^?\\s]+)\\?([QqBb])\\?([^?]*)\\?=";
var ENCODED_WORD_REGEX = new RegExp(ENCODED_WORD_PATTERN, "g");
var WORD_SEPARATOR_REGEX = /^[ \t\r\n]+$/;
var ENCODED_WORDS_ONLY_REGEX = new RegExp(`^(?:${ENCODED_WORD_PATTERN}\\s*)+$`);
function isEncodedWordsOnly(str) {
  return ENCODED_WORDS_ONLY_REGEX.test(str);
}
function splitEncodedWords(str) {
  const tokens = [];
  ENCODED_WORD_REGEX.lastIndex = 0;
  let pos = 0;
  let match2;
  while (match2 = ENCODED_WORD_REGEX.exec(str)) {
    if (match2.index > pos) {
      tokens.push({ text: str.substring(pos, match2.index) });
    }
    tokens.push({ charset: match2[1], encoding: match2[2], encodedText: match2[3] });
    pos = match2.index + match2[0].length;
  }
  if (pos < str.length) {
    tokens.push({ text: str.substring(pos) });
  }
  return tokens;
}
function canJoinWords(left, right) {
  const encoding = left.encoding.toUpperCase();
  if (left.charset !== right.charset || encoding !== right.encoding.toUpperCase()) {
    return false;
  }
  if (encoding === "B") {
    return left.encodedText.length % 4 === 0 && !left.padded;
  }
  return true;
}
function renderTokens(tokens, joinWords) {
  let result = "";
  let pending = null;
  for (let i = 0; i < tokens.length; i++) {
    const token = tokens[i];
    if (token.text !== void 0) {
      const nextToken = tokens[i + 1];
      if (pending && nextToken && nextToken.text === void 0 && WORD_SEPARATOR_REGEX.test(token.text)) {
        continue;
      }
      if (pending) {
        result += decodeWord(pending.charset, pending.encoding, pending.encodedText);
        pending = null;
      }
      result += token.text;
      continue;
    }
    if (pending && joinWords && canJoinWords(pending, token)) {
      pending.encodedText += token.encodedText;
      pending.padded = token.encodedText.endsWith("=");
      continue;
    }
    if (pending) {
      result += decodeWord(pending.charset, pending.encoding, pending.encodedText);
    }
    pending = {
      charset: token.charset,
      encoding: token.encoding,
      encodedText: token.encodedText,
      padded: token.encodedText.endsWith("=")
    };
  }
  if (pending) {
    result += decodeWord(pending.charset, pending.encoding, pending.encodedText);
  }
  return result;
}
function decodeWords(str) {
  const tokens = splitEncodedWords((str || "").toString());
  const result = renderTokens(tokens, true);
  return result.indexOf("\uFFFD") < 0 ? result : renderTokens(tokens, false);
}
function decodeURIComponentWithCharset(encodedStr, charset) {
  charset = charset || "utf-8";
  let encodedBytes = [];
  for (let i = 0; i < encodedStr.length; i++) {
    let c = encodedStr.charAt(i);
    const high = c === "%" ? hexNibble(encodedStr.charCodeAt(i + 1)) : -1;
    const low = high >= 0 ? hexNibble(encodedStr.charCodeAt(i + 2)) : -1;
    if (low >= 0) {
      encodedBytes.push(high << 4 | low);
      i += 2;
    } else if (c.charCodeAt(0) > 126) {
      const bytes = textEncoder.encode(c);
      for (let j = 0; j < bytes.length; j++) {
        encodedBytes.push(bytes[j]);
      }
    } else {
      encodedBytes.push(c.charCodeAt(0));
    }
  }
  const byteStr = new ArrayBuffer(encodedBytes.length);
  const dataView = new DataView(byteStr);
  for (let i = 0, len = encodedBytes.length; i < len; i++) {
    dataView.setUint8(i, encodedBytes[i]);
  }
  return decodeCharset(byteStr, charset);
}
function decodeParameterValueContinuations(header) {
  let paramKeys = /* @__PURE__ */ new Map();
  Object.keys(header.params).forEach((key) => {
    let match2 = key.match(/\*((\d+)\*?)?$/);
    if (!match2) {
      return;
    }
    let actualKey = key.slice(0, match2.index).toLowerCase();
    let nr = Number(match2[2]) || 0;
    let paramVal = paramKeys.get(actualKey);
    if (!paramVal) {
      paramVal = {
        charset: null,
        values: []
      };
      paramKeys.set(actualKey, paramVal);
    }
    let value = header.params[key];
    let encoded = match2[0].charAt(match2[0].length - 1) === "*";
    if (nr === 0 && encoded && (match2 = value.match(/^([^']*)'[^']*'(.*)$/))) {
      paramVal.charset = match2[1] || "utf-8";
      value = match2[2];
    }
    paramVal.values.push({ nr, value, encoded });
    delete header.params[key];
  });
  paramKeys.forEach((paramVal, key) => {
    if (Object.prototype.hasOwnProperty.call(header.params, key)) {
      return;
    }
    let result = "";
    let pending = "";
    for (let part of paramVal.values.sort((a, b) => a.nr - b.nr)) {
      if (part.encoded) {
        pending += part.value;
        continue;
      }
      if (pending) {
        result += decodeURIComponentWithCharset(pending, paramVal.charset);
        pending = "";
      }
      result += part.value;
    }
    if (pending) {
      result += decodeURIComponentWithCharset(pending, paramVal.charset);
    }
    header.params[key] = result;
  });
}

// ../../../home/claude/wt-scale/backend/node_modules/postal-mime/dist/esm/pass-through-decoder.js
var PassThroughDecoder = class {
  constructor() {
    this.chunks = [];
    this.runBuffer = null;
    this.runStart = 0;
    this.runEnd = 0;
    this.pendingLineBreak = null;
  }
  // Whether the bytes sit in the run's buffer right at the end of the run
  continuesRun(bytes) {
    return bytes.buffer === this.runBuffer && bytes.byteOffset === this.runEnd;
  }
  flushRun() {
    if (this.runBuffer && this.runEnd > this.runStart) {
      this.chunks.push(new Uint8Array(this.runBuffer, this.runStart, this.runEnd - this.runStart));
    }
    this.runBuffer = null;
  }
  update(line, lineBreak) {
    const pending = this.pendingLineBreak;
    if (pending && this.continuesRun(pending) && line.buffer === this.runBuffer && line.byteOffset === this.runEnd + pending.byteLength) {
      this.runEnd = line.byteOffset + line.byteLength;
    } else {
      this.flushRun();
      if (pending) {
        this.chunks.push(pending);
      }
      this.runBuffer = line.buffer;
      this.runStart = line.byteOffset;
      this.runEnd = line.byteOffset + line.byteLength;
    }
    this.pendingLineBreak = lineBreak;
  }
  // A part ended by the end of the message has no boundary to own its final line
  // break, so there it stays content
  finalize(boundaryEnded = false) {
    const pending = this.pendingLineBreak;
    if (!boundaryEnded && pending) {
      if (this.continuesRun(pending)) {
        this.runEnd += pending.byteLength;
      } else {
        this.flushRun();
        this.chunks.push(pending);
      }
    }
    this.flushRun();
    return blobToArrayBuffer(new Blob(this.chunks, { type: "application/octet-stream" }));
  }
};

// ../../../home/claude/wt-scale/backend/node_modules/postal-mime/dist/esm/chunk-writer.js
var ChunkWriter = class {
  constructor(maxChunkSize = 100 * 1024) {
    this.maxChunkSize = maxChunkSize;
    this.buffer = null;
    this.bufferPos = 0;
    this.chunks = [];
  }
  writeByte(byte) {
    if (!this.buffer || this.bufferPos >= this.buffer.length) {
      this.flush();
      this.buffer ??= new Uint8Array(this.maxChunkSize);
    }
    this.buffer[this.bufferPos++] = byte;
  }
  // Copied in runs rather than a byte at a time
  writeBytes(bytes, start = 0, end = bytes.length) {
    while (start < end) {
      if (!this.buffer || this.bufferPos >= this.buffer.length) {
        this.flush();
        this.buffer ??= new Uint8Array(this.maxChunkSize);
      }
      const count2 = Math.min(end - start, this.buffer.length - this.bufferPos);
      this.buffer.set(bytes.subarray(start, start + count2), this.bufferPos);
      this.bufferPos += count2;
      start += count2;
    }
  }
  /**
   * Keeps a buffer the caller hands over and will not touch again. A large one is kept as
   * a chunk of its own instead of being copied, a small one is copied like any other write.
   */
  append(bytes) {
    if (bytes.length >= this.maxChunkSize / 2) {
      this.flush();
      this.chunks.push(bytes);
    } else {
      this.writeBytes(bytes);
    }
  }
  flush() {
    if (this.buffer && this.bufferPos) {
      this.chunks.push(this.buffer.slice(0, this.bufferPos));
      this.bufferPos = 0;
    }
  }
  finalize() {
    this.flush();
    return blobToArrayBuffer(new Blob(this.chunks, { type: "application/octet-stream" }));
  }
};

// ../../../home/claude/wt-scale/backend/node_modules/postal-mime/dist/esm/base64-decoder.js
var Base64Decoder = class {
  constructor(opts) {
    opts = opts || {};
    this.decoder = opts.decoder || new TextDecoder();
    this.maxChunkSize = 100 * 1024;
    this.output = new ChunkWriter();
    this.remainder = "";
  }
  pushChunk(base64Str) {
    if (base64Str.length) {
      this.output.append(new Uint8Array(decodeBase64(base64Str)));
    }
  }
  flushRemainder() {
    this.pushChunk(this.remainder);
    this.remainder = "";
  }
  update(buffer) {
    let str = this.decoder.decode(buffer).replace(/[^a-zA-Z0-9+/=]+/g, "");
    let start = 0;
    let end;
    while ((end = str.indexOf("=", start)) >= 0) {
      this.remainder += str.substring(start, end);
      this.flushRemainder();
      start = end + 1;
    }
    this.remainder += str.substring(start);
    if (this.remainder.length >= this.maxChunkSize) {
      const alignedLength = Math.floor(this.remainder.length / 4) * 4;
      this.pushChunk(this.remainder.substring(0, alignedLength));
      this.remainder = this.remainder.substring(alignedLength);
    }
  }
  finalize() {
    this.flushRemainder();
    return this.output.finalize();
  }
};

// ../../../home/claude/wt-scale/backend/node_modules/postal-mime/dist/esm/qp-decoder.js
var CHR_EQUALS = 61;
var QPDecoder = class {
  constructor() {
    this.output = new ChunkWriter();
    this.pendingLineBreak = null;
  }
  writeLineBreak() {
    if (this.pendingLineBreak) {
      this.output.writeBytes(this.pendingLineBreak);
    }
  }
  // Quoted-printable source is 7 bit by definition, so it is decoded byte by byte and
  // the result is handed on as bytes. Running the body charset over the encoded source
  // instead corrupted every part whose charset was not ASCII compatible: the same
  // content that decoded correctly in base64 came out as mojibake in quoted-printable.
  //
  // As in PassThroughDecoder, a hard line break is only written once the next line
  // arrives, so the CRLF that belongs to a following boundary is not decoded as content,
  // and the break written is the one the line came with.
  update(line, lineBreak) {
    this.writeLineBreak();
    let len = line.length;
    while (len > 0 && isWsp(line[len - 1])) {
      len--;
    }
    const softBreak = len > 0 && line[len - 1] === CHR_EQUALS;
    if (softBreak) {
      len--;
    }
    let literalStart = 0;
    for (let i = 0; i < len; i++) {
      if (line[i] !== CHR_EQUALS || i + 2 >= len) {
        continue;
      }
      const high = hexNibble(line[i + 1]);
      const low = hexNibble(line[i + 2]);
      if (high < 0 || low < 0) {
        continue;
      }
      this.output.writeBytes(line, literalStart, i);
      this.output.writeByte(high << 4 | low);
      i += 2;
      literalStart = i + 1;
    }
    this.output.writeBytes(line, literalStart, len);
    this.pendingLineBreak = softBreak ? null : lineBreak;
  }
  // see PassThroughDecoder.finalize
  finalize(boundaryEnded = false) {
    if (!boundaryEnded) {
      this.writeLineBreak();
    }
    return this.output.finalize();
  }
};

// ../../../home/claude/wt-scale/backend/node_modules/postal-mime/dist/esm/errors.js
var ERROR_TYPES = {
  EINVALIDOPTION: TypeError,
  EINVALIDINPUT: TypeError,
  EPARSERREUSED: Error,
  EMAXNESTINGDEPTH: Error,
  EMAXHEADERSIZE: Error,
  EMAXPARTCOUNT: Error,
  EMAXFORWARDEDADDRESSES: Error
};
function createError(code, message) {
  const error = new ERROR_TYPES[code](message);
  error.code = code;
  return error;
}

// ../../../home/claude/wt-scale/backend/node_modules/postal-mime/dist/esm/mime-node.js
var headerDecoder = new TextDecoder("utf-8", { ignoreBOM: true });
var FLOWED_JOIN_INTERVAL = 4096;
var HEADER_LINE_MIN_COST = 64;
var trimWsp = (str) => {
  let start = 0;
  let end = str.length;
  while (start < end && isWsp(str.charCodeAt(start))) {
    start++;
  }
  while (end > start && isWsp(str.charCodeAt(end - 1))) {
    end--;
  }
  return str.slice(start, end);
};
var FIELD_START = /^(?:From |[!-9;-~]*[ \t]*:)/;
var CONTENT_HEADERS = /* @__PURE__ */ new Set([
  "content-type",
  "content-transfer-encoding",
  "content-disposition",
  "content-id",
  "content-description"
]);
var MimeNode = class {
  constructor(options) {
    this.options = options;
    this.postalMime = options.postalMime;
    const limits2 = this.postalMime.limits;
    this.postalMime.counters.partCount++;
    if (this.postalMime.counters.partCount > limits2.maxPartCount) {
      throw createError("EMAXPARTCOUNT", `Maximum MIME part count of ${limits2.maxPartCount} parts exceeded`);
    }
    this.childNodes = [];
    this.finalizedChildCount = 0;
    if (options.parentNode) {
      this.parentNode = options.parentNode;
      this.depth = this.parentNode.depth + 1;
      if (this.depth > limits2.maxNestingDepth) {
        throw createError("EMAXNESTINGDEPTH", `Maximum MIME nesting depth of ${limits2.maxNestingDepth} levels exceeded`);
      }
      options.parentNode.childNodes.push(this);
    } else {
      this.depth = 0;
    }
    this.state = "header";
    this.headerLines = [];
    const parentMultipartType = options.parentMultipartType || null;
    const defaultContentType = parentMultipartType === "digest" ? "message/rfc822" : "text/plain";
    this.contentType = {
      value: defaultContentType,
      parsed: { value: defaultContentType, params: {} },
      multipart: false
    };
    this.contentTransferEncoding = {
      value: "8bit",
      encoding: ""
    };
    this.contentDisposition = {
      value: "",
      parsed: { value: "", params: {} }
    };
    this.headers = [];
    this.rawHeaderLines = [];
    this.contentDecoder = null;
    this.content = null;
  }
  // `transferEncoding` is the lowercased token of the header, see processHeaders. It is
  // matched whole: `x-base64` or `7bit-base64` is no encoding Python or mailparser
  // decode, and decoding it here rendered as markup a body every other reader keeps as
  // inert base64
  setupContentDecoder(transferEncoding) {
    if (transferEncoding === "base64") {
      this.contentDecoder = new Base64Decoder();
    } else if (transferEncoding === "quoted-printable") {
      this.contentDecoder = new QPDecoder();
    } else {
      this.contentDecoder = new PassThroughDecoder();
    }
  }
  // `boundaryEnded` tells that the part was ended by a multipart boundary, which owns
  // the line break after the last line of the part (RFC 2046 5.1.1)
  async finalize(boundaryEnded = false) {
    if (this.state === "finished") {
      return;
    }
    if (this.state === "header") {
      this.endHeaders();
    }
    this.postalMime.boundaries.remove(this);
    await this.finalizeChildNodes(boundaryEnded);
    this.content = this.contentDecoder ? await this.contentDecoder.finalize(boundaryEnded) : null;
    this.contentDecoder = null;
    this.state = "finished";
  }
  async finalizeChildNodes(boundaryEnded = false) {
    while (this.finalizedChildCount < this.childNodes.length) {
      await this.childNodes[this.finalizedChildCount++].finalize(boundaryEnded);
    }
  }
  // Strip RFC 822 comments (parenthesized text) from structured header values.
  //
  // Inside an unquoted parameter value a parenthesis that continues the current token is
  // content, because `filename=Invoice(1).pdf` is a filename and not a token followed by
  // a comment, and deleting the parens silently renames the attachment.
  stripComments(str) {
    let result = "";
    let depth = 0;
    let escaped = false;
    let inQuote = false;
    let commentStart = -1;
    let inParameterValue = false;
    let runStart = 0;
    const drop = (i) => {
      result += str.slice(runStart, i);
      runStart = i + 1;
    };
    let keptAny = false;
    let endsWithWsp = false;
    const keep = (i) => {
      keptAny = true;
      endsWithWsp = isWsp(str.charCodeAt(i));
    };
    const opensComment = () => !inParameterValue || !keptAny || endsWithWsp;
    for (let i = 0; i < str.length; i++) {
      const chr = str.charAt(i);
      if (escaped) {
        escaped = false;
      } else if (chr === "\\") {
        escaped = true;
      } else if (chr === '"' && depth === 0) {
        inQuote = !inQuote;
      } else if (!inQuote) {
        if (chr === "(" && opensComment()) {
          if (depth === 0) {
            commentStart = i;
          }
          depth++;
          drop(i);
          continue;
        }
        if (chr === ")" && depth > 0) {
          depth--;
          drop(i);
          continue;
        }
        if (depth === 0) {
          if (chr === "=") {
            inParameterValue = true;
          } else if (chr === ";") {
            inParameterValue = false;
          }
        }
      }
      if (depth === 0) {
        keep(i);
      } else {
        drop(i);
      }
    }
    if (depth === 0) {
      return result + str.slice(runStart);
    }
    return str.indexOf(";", commentStart) < 0 ? result + str.slice(runStart) : str;
  }
  parseStructuredHeader(str) {
    str = this.stripComments(str);
    let response = {
      value: "",
      params: {}
    };
    let key = false;
    let value = "";
    let stage = "value";
    let pendingSpace = "";
    let quoteClosed = false;
    let quote = false;
    let escaped = false;
    let chr;
    const flushSpace = () => {
      if (value.length) {
        value += pendingSpace;
      }
      pendingSpace = "";
    };
    let runStart = -1;
    const closeRun = (end) => {
      if (runStart >= 0) {
        value += str.slice(runStart, end);
        runStart = -1;
      }
    };
    const addChr = (i) => {
      if (runStart < 0) {
        flushSpace();
        runStart = i;
      }
    };
    const takeValue = () => {
      const result = value;
      value = "";
      pendingSpace = "";
      quoteClosed = false;
      return result;
    };
    const storeParam = (name, result) => {
      if (name && !Object.prototype.hasOwnProperty.call(response.params, name)) {
        response.params[name] = result;
      }
    };
    const storeValue = () => {
      const result = takeValue();
      if (key === false) {
        response.value = result;
      } else {
        storeParam(key, result);
      }
    };
    const storeEmptyKey = () => {
      storeParam(takeValue().trim().toLowerCase(), "");
    };
    for (let i = 0, len = str.length; i < len; i++) {
      chr = str.charAt(i);
      switch (stage) {
        case "key":
          if (chr === "=") {
            closeRun(i);
            key = takeValue().trim().toLowerCase();
            stage = "value";
            break;
          }
          if (chr === ";") {
            closeRun(i);
            storeEmptyKey();
            break;
          }
          if (runStart < 0) {
            runStart = i;
          }
          break;
        case "value":
          if (quoteClosed && chr !== ";") {
            escaped = false;
            break;
          }
          if (escaped) {
            addChr(i);
          } else if (quote && chr === "\\") {
            closeRun(i);
            escaped = true;
            continue;
          } else if (quote && chr === quote) {
            closeRun(i);
            quote = false;
            quoteClosed = true;
          } else if (!quote && chr === '"') {
            closeRun(i);
            quote = chr;
            flushSpace();
          } else if (!quote && chr === ";") {
            closeRun(i);
            storeValue();
            stage = "key";
          } else if (!quote && (chr === " " || chr === "	")) {
            closeRun(i);
            pendingSpace += chr;
          } else {
            addChr(i);
          }
          escaped = false;
          break;
      }
    }
    closeRun(str.length);
    if (stage === "value") {
      storeValue();
    } else {
      storeEmptyKey();
    }
    if (response.value) {
      response.value = response.value.toLowerCase();
    }
    decodeParameterValueContinuations(response);
    return response;
  }
  // Unfolds format=flowed text (RFC 3676 4.1). A line is read as its quote marks, one
  // space of stuffing and its content, in that order, and a line whose content ends in a
  // space is flowed: the next line of the same quote depth continues its paragraph. The
  // paragraph ends at a fixed line, at a change of quote depth and at the signature
  // separator, which is neither flowed nor fixed. Joining a quoted paragraph used to
  // leave the quote marks of the continuation lines inside the text, so a quoted reply
  // read `> one > two` instead of `> one two`.
  //
  // The quote marks and stuffing of the first line of a paragraph are kept as they were
  // written, so a fixed quoted line comes out exactly as it went in. An unquoted stuffed
  // line loses its stuffing, which is all the stuffing is for.
  decodeFlowedText(str, delSp) {
    const chunks = [];
    let parts = [];
    let flowed = false;
    let depth = 0;
    for (let lineStart = 0; lineStart <= str.length; ) {
      let lineEnd = str.indexOf("\n", lineStart);
      if (lineEnd < 0) {
        lineEnd = str.length;
      }
      const line = str.slice(lineStart, lineEnd);
      let quoteDepth = 0;
      while (line.charCodeAt(quoteDepth) === 62) {
        quoteDepth++;
      }
      const contentStart = line.charCodeAt(quoteDepth) === 32 ? quoteDepth + 1 : quoteDepth;
      const content = line.slice(contentStart);
      const isSignature = content === "-- ";
      if (flowed && quoteDepth === depth && !isSignature) {
        if (delSp) {
          const last = parts[parts.length - 1];
          parts[parts.length - 1] = last.slice(0, -1);
        }
        parts.push(content);
      } else {
        if (lineStart) {
          parts.push("\n");
        }
        parts.push(quoteDepth ? line : content);
      }
      flowed = !isSignature && content.endsWith(" ");
      depth = quoteDepth;
      if (parts.length >= FLOWED_JOIN_INTERVAL) {
        const last = parts.pop();
        chunks.push(parts.join(""));
        parts = [last];
      }
      lineStart = lineEnd + 1;
    }
    chunks.push(parts.join(""));
    return chunks.join("");
  }
  getTextContent() {
    if (!this.content) {
      return "";
    }
    let str = decodeText(this.content, this.contentType.parsed.params.charset, this.contentType.parsed.value === "text/html").replace(/\r\n/g, "\n");
    if (this.contentType.parsed.value === "text/plain" && /^flowed$/i.test(this.contentType.parsed.params.format)) {
      str = this.decodeFlowedText(str, /^yes$/i.test(this.contentType.parsed.params.delsp));
    }
    return str;
  }
  processHeaders() {
    let foldedLines = [];
    for (let line of this.headerLines) {
      if (foldedLines.length && /^[ \t]/.test(line)) {
        foldedLines[foldedLines.length - 1].push(line);
      } else {
        foldedLines.push([line]);
      }
    }
    let seenContentHeaders = /* @__PURE__ */ new Set();
    for (let parts of foldedLines) {
      let rawLine = parts.join("\n");
      let sep = rawLine.indexOf(":");
      let rawKey = sep < 0 ? rawLine : rawLine.slice(0, sep);
      this.rawHeaderLines.push({
        key: rawKey.toLowerCase(),
        line: rawLine
      });
      let unfoldedLine = parts.join("");
      sep = unfoldedLine.indexOf(":");
      let key = sep < 0 ? unfoldedLine : unfoldedLine.slice(0, sep);
      let value = sep < 0 ? "" : trimWsp(foldLineBreaks(unfoldedLine.slice(sep + 1)));
      this.headers.push({ key: key.toLowerCase(), originalKey: key, value });
      const lowerKey = key.toLowerCase();
      if (CONTENT_HEADERS.has(lowerKey) && !seenContentHeaders.has(lowerKey)) {
        seenContentHeaders.add(lowerKey);
        switch (lowerKey) {
          case "content-type":
            this.contentType.value = value;
            break;
          case "content-transfer-encoding":
            this.contentTransferEncoding.value = value;
            break;
          case "content-disposition":
            this.contentDisposition.value = value;
            break;
          case "content-id":
            this.contentId = value;
            break;
          case "content-description":
            this.contentDescription = value;
            break;
        }
      }
    }
    this.contentType.parsed = this.parseStructuredHeader(this.contentType.value);
    this.contentType.multipart = /^multipart\//i.test(this.contentType.parsed.value) ? this.contentType.parsed.value.slice(this.contentType.parsed.value.indexOf("/") + 1) : false;
    let boundary = this.contentType.multipart ? (this.contentType.parsed.params.boundary || "").trimEnd() : "";
    if (/[^\x00-\x7f]/.test(boundary)) {
      boundary = "";
    }
    if (this.contentType.multipart && !boundary) {
      this.contentType.parsed.value = "text/plain";
      this.contentType.multipart = false;
    }
    if (this.contentType.multipart) {
      this.postalMime.boundaries.push(boundary, this);
    }
    this.contentDisposition.parsed = this.parseStructuredHeader(this.contentDisposition.value);
    const disposition = this.contentDisposition.parsed.value;
    const dispositionEnd = disposition.search(/[ \t]/);
    if (dispositionEnd >= 0) {
      this.contentDisposition.parsed.value = disposition.slice(0, dispositionEnd);
    }
    this.contentTransferEncoding.encoding = (this.stripComments(this.contentTransferEncoding.value).toLowerCase().match(/^[ \t]*([\w-]+)/) || ["", ""])[1];
    this.setupContentDecoder(this.contentTransferEncoding.encoding);
    this.headerLines = [];
  }
  // Ends the header section and sets up the body
  endHeaders() {
    this.state = "body";
    this.processHeaders();
  }
  // Returns true when the line was not consumed: the headers ended with the line before
  // it, and the parser has to read it again, since the boundary this part declares was
  // not known yet when the line was checked for one
  feed(line, lineBreak) {
    switch (this.state) {
      case "header": {
        if (!line.length) {
          this.endHeaders();
          return false;
        }
        this.postalMime.counters.headerSize += Math.max(line.length, HEADER_LINE_MIN_COST);
        const maxHeadersSize = this.postalMime.limits.maxHeadersSize;
        if (this.postalMime.counters.headerSize > maxHeadersSize) {
          throw createError("EMAXHEADERSIZE", `Maximum header size of ${maxHeadersSize} bytes exceeded`);
        }
        const text = decodeUtf8OrWindows1252(line, headerDecoder);
        if (!isWsp(line[0]) && !FIELD_START.test(text)) {
          this.endHeaders();
          return true;
        }
        this.headerLines.push(text);
        break;
      }
      case "body":
        if (this.contentDecoder) {
          this.contentDecoder.update(line, lineBreak);
        }
        break;
    }
    return false;
  }
};

// ../../../home/claude/wt-scale/backend/node_modules/postal-mime/dist/esm/boundary-stack.js
var keyDecoder = new TextDecoder("utf-8", { ignoreBOM: true });
var BoundaryStack = class {
  constructor() {
    this.byValue = /* @__PURE__ */ new Map();
    this.byNode = /* @__PURE__ */ new Map();
    this.lengths = /* @__PURE__ */ new Map();
    this.nextOrder = 0;
  }
  get size() {
    return this.byNode.size;
  }
  /** Registers the boundary of a multipart node, which must be ASCII and not end in whitespace */
  push(value, node) {
    const boundary = { value, node, order: this.nextOrder++ };
    const list2 = this.byValue.get(value);
    if (list2) {
      list2.push(boundary);
    } else {
      this.byValue.set(value, [boundary]);
    }
    this.byNode.set(node, boundary);
    this.lengths.set(value.length, (this.lengths.get(value.length) || 0) + 1);
  }
  /** Removes the boundary of a node, if it registered one */
  remove(node) {
    const boundary = this.byNode.get(node);
    if (!boundary) {
      return;
    }
    this.byNode.delete(node);
    const list2 = this.byValue.get(boundary.value);
    if (list2.length === 1) {
      this.byValue.delete(boundary.value);
    } else {
      list2.splice(list2.indexOf(boundary), 1);
    }
    const count2 = this.lengths.get(boundary.value.length) - 1;
    if (count2) {
      this.lengths.set(boundary.value.length, count2);
    } else {
      this.lengths.delete(boundary.value.length);
    }
  }
  /**
   * Finds the boundary a line delimits or terminates: `--` and the boundary, optionally
   * `--`, then optional whitespace (RFC 2046 5.1.1). When the line matches more than one
   * open boundary, the outermost wins: a boundary may not appear inside the parts it
   * delimits, and when a nested multipart declares the boundary of an ancestor anyway, or
   * one that the ancestor's terminator matches, the ancestor's delimiter is the one every
   * other parser reads the line as. Reading it as the nested one instead gave the nested
   * multipart parts, and an attachment after the ancestor's terminator, that Python and
   * Go leave in the epilogue.
   */
  match(line) {
    if (!this.byNode.size || line.length <= 2 || line[0] !== 45 || line[1] !== 45) {
      return null;
    }
    let end = line.length;
    while (end > 2 && isWsp(line[end - 1])) {
      end--;
    }
    const delimiter = this.find(line, end);
    const terminator = end - 2 >= 2 && line[end - 1] === 45 && line[end - 2] === 45 ? this.find(line, end - 2) : null;
    if (terminator && (!delimiter || terminator.order < delimiter.order)) {
      return { node: terminator.node, isTerminator: true };
    }
    return delimiter ? { node: delimiter.node, isTerminator: false } : null;
  }
  // the outermost open boundary equal to line[2..end]
  find(line, end) {
    if (!this.lengths.has(end - 2)) {
      return null;
    }
    const list2 = this.byValue.get(keyDecoder.decode(line.subarray(2, end)));
    return list2 ? list2[0] : null;
  }
};

// ../../../home/claude/wt-scale/backend/node_modules/postal-mime/dist/esm/html-entities.js
var htmlEntities = {
  "&AElig": "\xC6",
  "&AElig;": "\xC6",
  "&AMP": "&",
  "&AMP;": "&",
  "&Aacute": "\xC1",
  "&Aacute;": "\xC1",
  "&Abreve;": "\u0102",
  "&Acirc": "\xC2",
  "&Acirc;": "\xC2",
  "&Acy;": "\u0410",
  "&Afr;": "\u{1D504}",
  "&Agrave": "\xC0",
  "&Agrave;": "\xC0",
  "&Alpha;": "\u0391",
  "&Amacr;": "\u0100",
  "&And;": "\u2A53",
  "&Aogon;": "\u0104",
  "&Aopf;": "\u{1D538}",
  "&ApplyFunction;": "\u2061",
  "&Aring": "\xC5",
  "&Aring;": "\xC5",
  "&Ascr;": "\u{1D49C}",
  "&Assign;": "\u2254",
  "&Atilde": "\xC3",
  "&Atilde;": "\xC3",
  "&Auml": "\xC4",
  "&Auml;": "\xC4",
  "&Backslash;": "\u2216",
  "&Barv;": "\u2AE7",
  "&Barwed;": "\u2306",
  "&Bcy;": "\u0411",
  "&Because;": "\u2235",
  "&Bernoullis;": "\u212C",
  "&Beta;": "\u0392",
  "&Bfr;": "\u{1D505}",
  "&Bopf;": "\u{1D539}",
  "&Breve;": "\u02D8",
  "&Bscr;": "\u212C",
  "&Bumpeq;": "\u224E",
  "&CHcy;": "\u0427",
  "&COPY": "\xA9",
  "&COPY;": "\xA9",
  "&Cacute;": "\u0106",
  "&Cap;": "\u22D2",
  "&CapitalDifferentialD;": "\u2145",
  "&Cayleys;": "\u212D",
  "&Ccaron;": "\u010C",
  "&Ccedil": "\xC7",
  "&Ccedil;": "\xC7",
  "&Ccirc;": "\u0108",
  "&Cconint;": "\u2230",
  "&Cdot;": "\u010A",
  "&Cedilla;": "\xB8",
  "&CenterDot;": "\xB7",
  "&Cfr;": "\u212D",
  "&Chi;": "\u03A7",
  "&CircleDot;": "\u2299",
  "&CircleMinus;": "\u2296",
  "&CirclePlus;": "\u2295",
  "&CircleTimes;": "\u2297",
  "&ClockwiseContourIntegral;": "\u2232",
  "&CloseCurlyDoubleQuote;": "\u201D",
  "&CloseCurlyQuote;": "\u2019",
  "&Colon;": "\u2237",
  "&Colone;": "\u2A74",
  "&Congruent;": "\u2261",
  "&Conint;": "\u222F",
  "&ContourIntegral;": "\u222E",
  "&Copf;": "\u2102",
  "&Coproduct;": "\u2210",
  "&CounterClockwiseContourIntegral;": "\u2233",
  "&Cross;": "\u2A2F",
  "&Cscr;": "\u{1D49E}",
  "&Cup;": "\u22D3",
  "&CupCap;": "\u224D",
  "&DD;": "\u2145",
  "&DDotrahd;": "\u2911",
  "&DJcy;": "\u0402",
  "&DScy;": "\u0405",
  "&DZcy;": "\u040F",
  "&Dagger;": "\u2021",
  "&Darr;": "\u21A1",
  "&Dashv;": "\u2AE4",
  "&Dcaron;": "\u010E",
  "&Dcy;": "\u0414",
  "&Del;": "\u2207",
  "&Delta;": "\u0394",
  "&Dfr;": "\u{1D507}",
  "&DiacriticalAcute;": "\xB4",
  "&DiacriticalDot;": "\u02D9",
  "&DiacriticalDoubleAcute;": "\u02DD",
  "&DiacriticalGrave;": "`",
  "&DiacriticalTilde;": "\u02DC",
  "&Diamond;": "\u22C4",
  "&DifferentialD;": "\u2146",
  "&Dopf;": "\u{1D53B}",
  "&Dot;": "\xA8",
  "&DotDot;": "\u20DC",
  "&DotEqual;": "\u2250",
  "&DoubleContourIntegral;": "\u222F",
  "&DoubleDot;": "\xA8",
  "&DoubleDownArrow;": "\u21D3",
  "&DoubleLeftArrow;": "\u21D0",
  "&DoubleLeftRightArrow;": "\u21D4",
  "&DoubleLeftTee;": "\u2AE4",
  "&DoubleLongLeftArrow;": "\u27F8",
  "&DoubleLongLeftRightArrow;": "\u27FA",
  "&DoubleLongRightArrow;": "\u27F9",
  "&DoubleRightArrow;": "\u21D2",
  "&DoubleRightTee;": "\u22A8",
  "&DoubleUpArrow;": "\u21D1",
  "&DoubleUpDownArrow;": "\u21D5",
  "&DoubleVerticalBar;": "\u2225",
  "&DownArrow;": "\u2193",
  "&DownArrowBar;": "\u2913",
  "&DownArrowUpArrow;": "\u21F5",
  "&DownBreve;": "\u0311",
  "&DownLeftRightVector;": "\u2950",
  "&DownLeftTeeVector;": "\u295E",
  "&DownLeftVector;": "\u21BD",
  "&DownLeftVectorBar;": "\u2956",
  "&DownRightTeeVector;": "\u295F",
  "&DownRightVector;": "\u21C1",
  "&DownRightVectorBar;": "\u2957",
  "&DownTee;": "\u22A4",
  "&DownTeeArrow;": "\u21A7",
  "&Downarrow;": "\u21D3",
  "&Dscr;": "\u{1D49F}",
  "&Dstrok;": "\u0110",
  "&ENG;": "\u014A",
  "&ETH": "\xD0",
  "&ETH;": "\xD0",
  "&Eacute": "\xC9",
  "&Eacute;": "\xC9",
  "&Ecaron;": "\u011A",
  "&Ecirc": "\xCA",
  "&Ecirc;": "\xCA",
  "&Ecy;": "\u042D",
  "&Edot;": "\u0116",
  "&Efr;": "\u{1D508}",
  "&Egrave": "\xC8",
  "&Egrave;": "\xC8",
  "&Element;": "\u2208",
  "&Emacr;": "\u0112",
  "&EmptySmallSquare;": "\u25FB",
  "&EmptyVerySmallSquare;": "\u25AB",
  "&Eogon;": "\u0118",
  "&Eopf;": "\u{1D53C}",
  "&Epsilon;": "\u0395",
  "&Equal;": "\u2A75",
  "&EqualTilde;": "\u2242",
  "&Equilibrium;": "\u21CC",
  "&Escr;": "\u2130",
  "&Esim;": "\u2A73",
  "&Eta;": "\u0397",
  "&Euml": "\xCB",
  "&Euml;": "\xCB",
  "&Exists;": "\u2203",
  "&ExponentialE;": "\u2147",
  "&Fcy;": "\u0424",
  "&Ffr;": "\u{1D509}",
  "&FilledSmallSquare;": "\u25FC",
  "&FilledVerySmallSquare;": "\u25AA",
  "&Fopf;": "\u{1D53D}",
  "&ForAll;": "\u2200",
  "&Fouriertrf;": "\u2131",
  "&Fscr;": "\u2131",
  "&GJcy;": "\u0403",
  "&GT": ">",
  "&GT;": ">",
  "&Gamma;": "\u0393",
  "&Gammad;": "\u03DC",
  "&Gbreve;": "\u011E",
  "&Gcedil;": "\u0122",
  "&Gcirc;": "\u011C",
  "&Gcy;": "\u0413",
  "&Gdot;": "\u0120",
  "&Gfr;": "\u{1D50A}",
  "&Gg;": "\u22D9",
  "&Gopf;": "\u{1D53E}",
  "&GreaterEqual;": "\u2265",
  "&GreaterEqualLess;": "\u22DB",
  "&GreaterFullEqual;": "\u2267",
  "&GreaterGreater;": "\u2AA2",
  "&GreaterLess;": "\u2277",
  "&GreaterSlantEqual;": "\u2A7E",
  "&GreaterTilde;": "\u2273",
  "&Gscr;": "\u{1D4A2}",
  "&Gt;": "\u226B",
  "&HARDcy;": "\u042A",
  "&Hacek;": "\u02C7",
  "&Hat;": "^",
  "&Hcirc;": "\u0124",
  "&Hfr;": "\u210C",
  "&HilbertSpace;": "\u210B",
  "&Hopf;": "\u210D",
  "&HorizontalLine;": "\u2500",
  "&Hscr;": "\u210B",
  "&Hstrok;": "\u0126",
  "&HumpDownHump;": "\u224E",
  "&HumpEqual;": "\u224F",
  "&IEcy;": "\u0415",
  "&IJlig;": "\u0132",
  "&IOcy;": "\u0401",
  "&Iacute": "\xCD",
  "&Iacute;": "\xCD",
  "&Icirc": "\xCE",
  "&Icirc;": "\xCE",
  "&Icy;": "\u0418",
  "&Idot;": "\u0130",
  "&Ifr;": "\u2111",
  "&Igrave": "\xCC",
  "&Igrave;": "\xCC",
  "&Im;": "\u2111",
  "&Imacr;": "\u012A",
  "&ImaginaryI;": "\u2148",
  "&Implies;": "\u21D2",
  "&Int;": "\u222C",
  "&Integral;": "\u222B",
  "&Intersection;": "\u22C2",
  "&InvisibleComma;": "\u2063",
  "&InvisibleTimes;": "\u2062",
  "&Iogon;": "\u012E",
  "&Iopf;": "\u{1D540}",
  "&Iota;": "\u0399",
  "&Iscr;": "\u2110",
  "&Itilde;": "\u0128",
  "&Iukcy;": "\u0406",
  "&Iuml": "\xCF",
  "&Iuml;": "\xCF",
  "&Jcirc;": "\u0134",
  "&Jcy;": "\u0419",
  "&Jfr;": "\u{1D50D}",
  "&Jopf;": "\u{1D541}",
  "&Jscr;": "\u{1D4A5}",
  "&Jsercy;": "\u0408",
  "&Jukcy;": "\u0404",
  "&KHcy;": "\u0425",
  "&KJcy;": "\u040C",
  "&Kappa;": "\u039A",
  "&Kcedil;": "\u0136",
  "&Kcy;": "\u041A",
  "&Kfr;": "\u{1D50E}",
  "&Kopf;": "\u{1D542}",
  "&Kscr;": "\u{1D4A6}",
  "&LJcy;": "\u0409",
  "&LT": "<",
  "&LT;": "<",
  "&Lacute;": "\u0139",
  "&Lambda;": "\u039B",
  "&Lang;": "\u27EA",
  "&Laplacetrf;": "\u2112",
  "&Larr;": "\u219E",
  "&Lcaron;": "\u013D",
  "&Lcedil;": "\u013B",
  "&Lcy;": "\u041B",
  "&LeftAngleBracket;": "\u27E8",
  "&LeftArrow;": "\u2190",
  "&LeftArrowBar;": "\u21E4",
  "&LeftArrowRightArrow;": "\u21C6",
  "&LeftCeiling;": "\u2308",
  "&LeftDoubleBracket;": "\u27E6",
  "&LeftDownTeeVector;": "\u2961",
  "&LeftDownVector;": "\u21C3",
  "&LeftDownVectorBar;": "\u2959",
  "&LeftFloor;": "\u230A",
  "&LeftRightArrow;": "\u2194",
  "&LeftRightVector;": "\u294E",
  "&LeftTee;": "\u22A3",
  "&LeftTeeArrow;": "\u21A4",
  "&LeftTeeVector;": "\u295A",
  "&LeftTriangle;": "\u22B2",
  "&LeftTriangleBar;": "\u29CF",
  "&LeftTriangleEqual;": "\u22B4",
  "&LeftUpDownVector;": "\u2951",
  "&LeftUpTeeVector;": "\u2960",
  "&LeftUpVector;": "\u21BF",
  "&LeftUpVectorBar;": "\u2958",
  "&LeftVector;": "\u21BC",
  "&LeftVectorBar;": "\u2952",
  "&Leftarrow;": "\u21D0",
  "&Leftrightarrow;": "\u21D4",
  "&LessEqualGreater;": "\u22DA",
  "&LessFullEqual;": "\u2266",
  "&LessGreater;": "\u2276",
  "&LessLess;": "\u2AA1",
  "&LessSlantEqual;": "\u2A7D",
  "&LessTilde;": "\u2272",
  "&Lfr;": "\u{1D50F}",
  "&Ll;": "\u22D8",
  "&Lleftarrow;": "\u21DA",
  "&Lmidot;": "\u013F",
  "&LongLeftArrow;": "\u27F5",
  "&LongLeftRightArrow;": "\u27F7",
  "&LongRightArrow;": "\u27F6",
  "&Longleftarrow;": "\u27F8",
  "&Longleftrightarrow;": "\u27FA",
  "&Longrightarrow;": "\u27F9",
  "&Lopf;": "\u{1D543}",
  "&LowerLeftArrow;": "\u2199",
  "&LowerRightArrow;": "\u2198",
  "&Lscr;": "\u2112",
  "&Lsh;": "\u21B0",
  "&Lstrok;": "\u0141",
  "&Lt;": "\u226A",
  "&Map;": "\u2905",
  "&Mcy;": "\u041C",
  "&MediumSpace;": "\u205F",
  "&Mellintrf;": "\u2133",
  "&Mfr;": "\u{1D510}",
  "&MinusPlus;": "\u2213",
  "&Mopf;": "\u{1D544}",
  "&Mscr;": "\u2133",
  "&Mu;": "\u039C",
  "&NJcy;": "\u040A",
  "&Nacute;": "\u0143",
  "&Ncaron;": "\u0147",
  "&Ncedil;": "\u0145",
  "&Ncy;": "\u041D",
  "&NegativeMediumSpace;": "\u200B",
  "&NegativeThickSpace;": "\u200B",
  "&NegativeThinSpace;": "\u200B",
  "&NegativeVeryThinSpace;": "\u200B",
  "&NestedGreaterGreater;": "\u226B",
  "&NestedLessLess;": "\u226A",
  "&NewLine;": "\n",
  "&Nfr;": "\u{1D511}",
  "&NoBreak;": "\u2060",
  "&NonBreakingSpace;": "\xA0",
  "&Nopf;": "\u2115",
  "&Not;": "\u2AEC",
  "&NotCongruent;": "\u2262",
  "&NotCupCap;": "\u226D",
  "&NotDoubleVerticalBar;": "\u2226",
  "&NotElement;": "\u2209",
  "&NotEqual;": "\u2260",
  "&NotEqualTilde;": "\u2242\u0338",
  "&NotExists;": "\u2204",
  "&NotGreater;": "\u226F",
  "&NotGreaterEqual;": "\u2271",
  "&NotGreaterFullEqual;": "\u2267\u0338",
  "&NotGreaterGreater;": "\u226B\u0338",
  "&NotGreaterLess;": "\u2279",
  "&NotGreaterSlantEqual;": "\u2A7E\u0338",
  "&NotGreaterTilde;": "\u2275",
  "&NotHumpDownHump;": "\u224E\u0338",
  "&NotHumpEqual;": "\u224F\u0338",
  "&NotLeftTriangle;": "\u22EA",
  "&NotLeftTriangleBar;": "\u29CF\u0338",
  "&NotLeftTriangleEqual;": "\u22EC",
  "&NotLess;": "\u226E",
  "&NotLessEqual;": "\u2270",
  "&NotLessGreater;": "\u2278",
  "&NotLessLess;": "\u226A\u0338",
  "&NotLessSlantEqual;": "\u2A7D\u0338",
  "&NotLessTilde;": "\u2274",
  "&NotNestedGreaterGreater;": "\u2AA2\u0338",
  "&NotNestedLessLess;": "\u2AA1\u0338",
  "&NotPrecedes;": "\u2280",
  "&NotPrecedesEqual;": "\u2AAF\u0338",
  "&NotPrecedesSlantEqual;": "\u22E0",
  "&NotReverseElement;": "\u220C",
  "&NotRightTriangle;": "\u22EB",
  "&NotRightTriangleBar;": "\u29D0\u0338",
  "&NotRightTriangleEqual;": "\u22ED",
  "&NotSquareSubset;": "\u228F\u0338",
  "&NotSquareSubsetEqual;": "\u22E2",
  "&NotSquareSuperset;": "\u2290\u0338",
  "&NotSquareSupersetEqual;": "\u22E3",
  "&NotSubset;": "\u2282\u20D2",
  "&NotSubsetEqual;": "\u2288",
  "&NotSucceeds;": "\u2281",
  "&NotSucceedsEqual;": "\u2AB0\u0338",
  "&NotSucceedsSlantEqual;": "\u22E1",
  "&NotSucceedsTilde;": "\u227F\u0338",
  "&NotSuperset;": "\u2283\u20D2",
  "&NotSupersetEqual;": "\u2289",
  "&NotTilde;": "\u2241",
  "&NotTildeEqual;": "\u2244",
  "&NotTildeFullEqual;": "\u2247",
  "&NotTildeTilde;": "\u2249",
  "&NotVerticalBar;": "\u2224",
  "&Nscr;": "\u{1D4A9}",
  "&Ntilde": "\xD1",
  "&Ntilde;": "\xD1",
  "&Nu;": "\u039D",
  "&OElig;": "\u0152",
  "&Oacute": "\xD3",
  "&Oacute;": "\xD3",
  "&Ocirc": "\xD4",
  "&Ocirc;": "\xD4",
  "&Ocy;": "\u041E",
  "&Odblac;": "\u0150",
  "&Ofr;": "\u{1D512}",
  "&Ograve": "\xD2",
  "&Ograve;": "\xD2",
  "&Omacr;": "\u014C",
  "&Omega;": "\u03A9",
  "&Omicron;": "\u039F",
  "&Oopf;": "\u{1D546}",
  "&OpenCurlyDoubleQuote;": "\u201C",
  "&OpenCurlyQuote;": "\u2018",
  "&Or;": "\u2A54",
  "&Oscr;": "\u{1D4AA}",
  "&Oslash": "\xD8",
  "&Oslash;": "\xD8",
  "&Otilde": "\xD5",
  "&Otilde;": "\xD5",
  "&Otimes;": "\u2A37",
  "&Ouml": "\xD6",
  "&Ouml;": "\xD6",
  "&OverBar;": "\u203E",
  "&OverBrace;": "\u23DE",
  "&OverBracket;": "\u23B4",
  "&OverParenthesis;": "\u23DC",
  "&PartialD;": "\u2202",
  "&Pcy;": "\u041F",
  "&Pfr;": "\u{1D513}",
  "&Phi;": "\u03A6",
  "&Pi;": "\u03A0",
  "&PlusMinus;": "\xB1",
  "&Poincareplane;": "\u210C",
  "&Popf;": "\u2119",
  "&Pr;": "\u2ABB",
  "&Precedes;": "\u227A",
  "&PrecedesEqual;": "\u2AAF",
  "&PrecedesSlantEqual;": "\u227C",
  "&PrecedesTilde;": "\u227E",
  "&Prime;": "\u2033",
  "&Product;": "\u220F",
  "&Proportion;": "\u2237",
  "&Proportional;": "\u221D",
  "&Pscr;": "\u{1D4AB}",
  "&Psi;": "\u03A8",
  "&QUOT": '"',
  "&QUOT;": '"',
  "&Qfr;": "\u{1D514}",
  "&Qopf;": "\u211A",
  "&Qscr;": "\u{1D4AC}",
  "&RBarr;": "\u2910",
  "&REG": "\xAE",
  "&REG;": "\xAE",
  "&Racute;": "\u0154",
  "&Rang;": "\u27EB",
  "&Rarr;": "\u21A0",
  "&Rarrtl;": "\u2916",
  "&Rcaron;": "\u0158",
  "&Rcedil;": "\u0156",
  "&Rcy;": "\u0420",
  "&Re;": "\u211C",
  "&ReverseElement;": "\u220B",
  "&ReverseEquilibrium;": "\u21CB",
  "&ReverseUpEquilibrium;": "\u296F",
  "&Rfr;": "\u211C",
  "&Rho;": "\u03A1",
  "&RightAngleBracket;": "\u27E9",
  "&RightArrow;": "\u2192",
  "&RightArrowBar;": "\u21E5",
  "&RightArrowLeftArrow;": "\u21C4",
  "&RightCeiling;": "\u2309",
  "&RightDoubleBracket;": "\u27E7",
  "&RightDownTeeVector;": "\u295D",
  "&RightDownVector;": "\u21C2",
  "&RightDownVectorBar;": "\u2955",
  "&RightFloor;": "\u230B",
  "&RightTee;": "\u22A2",
  "&RightTeeArrow;": "\u21A6",
  "&RightTeeVector;": "\u295B",
  "&RightTriangle;": "\u22B3",
  "&RightTriangleBar;": "\u29D0",
  "&RightTriangleEqual;": "\u22B5",
  "&RightUpDownVector;": "\u294F",
  "&RightUpTeeVector;": "\u295C",
  "&RightUpVector;": "\u21BE",
  "&RightUpVectorBar;": "\u2954",
  "&RightVector;": "\u21C0",
  "&RightVectorBar;": "\u2953",
  "&Rightarrow;": "\u21D2",
  "&Ropf;": "\u211D",
  "&RoundImplies;": "\u2970",
  "&Rrightarrow;": "\u21DB",
  "&Rscr;": "\u211B",
  "&Rsh;": "\u21B1",
  "&RuleDelayed;": "\u29F4",
  "&SHCHcy;": "\u0429",
  "&SHcy;": "\u0428",
  "&SOFTcy;": "\u042C",
  "&Sacute;": "\u015A",
  "&Sc;": "\u2ABC",
  "&Scaron;": "\u0160",
  "&Scedil;": "\u015E",
  "&Scirc;": "\u015C",
  "&Scy;": "\u0421",
  "&Sfr;": "\u{1D516}",
  "&ShortDownArrow;": "\u2193",
  "&ShortLeftArrow;": "\u2190",
  "&ShortRightArrow;": "\u2192",
  "&ShortUpArrow;": "\u2191",
  "&Sigma;": "\u03A3",
  "&SmallCircle;": "\u2218",
  "&Sopf;": "\u{1D54A}",
  "&Sqrt;": "\u221A",
  "&Square;": "\u25A1",
  "&SquareIntersection;": "\u2293",
  "&SquareSubset;": "\u228F",
  "&SquareSubsetEqual;": "\u2291",
  "&SquareSuperset;": "\u2290",
  "&SquareSupersetEqual;": "\u2292",
  "&SquareUnion;": "\u2294",
  "&Sscr;": "\u{1D4AE}",
  "&Star;": "\u22C6",
  "&Sub;": "\u22D0",
  "&Subset;": "\u22D0",
  "&SubsetEqual;": "\u2286",
  "&Succeeds;": "\u227B",
  "&SucceedsEqual;": "\u2AB0",
  "&SucceedsSlantEqual;": "\u227D",
  "&SucceedsTilde;": "\u227F",
  "&SuchThat;": "\u220B",
  "&Sum;": "\u2211",
  "&Sup;": "\u22D1",
  "&Superset;": "\u2283",
  "&SupersetEqual;": "\u2287",
  "&Supset;": "\u22D1",
  "&THORN": "\xDE",
  "&THORN;": "\xDE",
  "&TRADE;": "\u2122",
  "&TSHcy;": "\u040B",
  "&TScy;": "\u0426",
  "&Tab;": "	",
  "&Tau;": "\u03A4",
  "&Tcaron;": "\u0164",
  "&Tcedil;": "\u0162",
  "&Tcy;": "\u0422",
  "&Tfr;": "\u{1D517}",
  "&Therefore;": "\u2234",
  "&Theta;": "\u0398",
  "&ThickSpace;": "\u205F\u200A",
  "&ThinSpace;": "\u2009",
  "&Tilde;": "\u223C",
  "&TildeEqual;": "\u2243",
  "&TildeFullEqual;": "\u2245",
  "&TildeTilde;": "\u2248",
  "&Topf;": "\u{1D54B}",
  "&TripleDot;": "\u20DB",
  "&Tscr;": "\u{1D4AF}",
  "&Tstrok;": "\u0166",
  "&Uacute": "\xDA",
  "&Uacute;": "\xDA",
  "&Uarr;": "\u219F",
  "&Uarrocir;": "\u2949",
  "&Ubrcy;": "\u040E",
  "&Ubreve;": "\u016C",
  "&Ucirc": "\xDB",
  "&Ucirc;": "\xDB",
  "&Ucy;": "\u0423",
  "&Udblac;": "\u0170",
  "&Ufr;": "\u{1D518}",
  "&Ugrave": "\xD9",
  "&Ugrave;": "\xD9",
  "&Umacr;": "\u016A",
  "&UnderBar;": "_",
  "&UnderBrace;": "\u23DF",
  "&UnderBracket;": "\u23B5",
  "&UnderParenthesis;": "\u23DD",
  "&Union;": "\u22C3",
  "&UnionPlus;": "\u228E",
  "&Uogon;": "\u0172",
  "&Uopf;": "\u{1D54C}",
  "&UpArrow;": "\u2191",
  "&UpArrowBar;": "\u2912",
  "&UpArrowDownArrow;": "\u21C5",
  "&UpDownArrow;": "\u2195",
  "&UpEquilibrium;": "\u296E",
  "&UpTee;": "\u22A5",
  "&UpTeeArrow;": "\u21A5",
  "&Uparrow;": "\u21D1",
  "&Updownarrow;": "\u21D5",
  "&UpperLeftArrow;": "\u2196",
  "&UpperRightArrow;": "\u2197",
  "&Upsi;": "\u03D2",
  "&Upsilon;": "\u03A5",
  "&Uring;": "\u016E",
  "&Uscr;": "\u{1D4B0}",
  "&Utilde;": "\u0168",
  "&Uuml": "\xDC",
  "&Uuml;": "\xDC",
  "&VDash;": "\u22AB",
  "&Vbar;": "\u2AEB",
  "&Vcy;": "\u0412",
  "&Vdash;": "\u22A9",
  "&Vdashl;": "\u2AE6",
  "&Vee;": "\u22C1",
  "&Verbar;": "\u2016",
  "&Vert;": "\u2016",
  "&VerticalBar;": "\u2223",
  "&VerticalLine;": "|",
  "&VerticalSeparator;": "\u2758",
  "&VerticalTilde;": "\u2240",
  "&VeryThinSpace;": "\u200A",
  "&Vfr;": "\u{1D519}",
  "&Vopf;": "\u{1D54D}",
  "&Vscr;": "\u{1D4B1}",
  "&Vvdash;": "\u22AA",
  "&Wcirc;": "\u0174",
  "&Wedge;": "\u22C0",
  "&Wfr;": "\u{1D51A}",
  "&Wopf;": "\u{1D54E}",
  "&Wscr;": "\u{1D4B2}",
  "&Xfr;": "\u{1D51B}",
  "&Xi;": "\u039E",
  "&Xopf;": "\u{1D54F}",
  "&Xscr;": "\u{1D4B3}",
  "&YAcy;": "\u042F",
  "&YIcy;": "\u0407",
  "&YUcy;": "\u042E",
  "&Yacute": "\xDD",
  "&Yacute;": "\xDD",
  "&Ycirc;": "\u0176",
  "&Ycy;": "\u042B",
  "&Yfr;": "\u{1D51C}",
  "&Yopf;": "\u{1D550}",
  "&Yscr;": "\u{1D4B4}",
  "&Yuml;": "\u0178",
  "&ZHcy;": "\u0416",
  "&Zacute;": "\u0179",
  "&Zcaron;": "\u017D",
  "&Zcy;": "\u0417",
  "&Zdot;": "\u017B",
  "&ZeroWidthSpace;": "\u200B",
  "&Zeta;": "\u0396",
  "&Zfr;": "\u2128",
  "&Zopf;": "\u2124",
  "&Zscr;": "\u{1D4B5}",
  "&aacute": "\xE1",
  "&aacute;": "\xE1",
  "&abreve;": "\u0103",
  "&ac;": "\u223E",
  "&acE;": "\u223E\u0333",
  "&acd;": "\u223F",
  "&acirc": "\xE2",
  "&acirc;": "\xE2",
  "&acute": "\xB4",
  "&acute;": "\xB4",
  "&acy;": "\u0430",
  "&aelig": "\xE6",
  "&aelig;": "\xE6",
  "&af;": "\u2061",
  "&afr;": "\u{1D51E}",
  "&agrave": "\xE0",
  "&agrave;": "\xE0",
  "&alefsym;": "\u2135",
  "&aleph;": "\u2135",
  "&alpha;": "\u03B1",
  "&amacr;": "\u0101",
  "&amalg;": "\u2A3F",
  "&amp": "&",
  "&amp;": "&",
  "&and;": "\u2227",
  "&andand;": "\u2A55",
  "&andd;": "\u2A5C",
  "&andslope;": "\u2A58",
  "&andv;": "\u2A5A",
  "&ang;": "\u2220",
  "&ange;": "\u29A4",
  "&angle;": "\u2220",
  "&angmsd;": "\u2221",
  "&angmsdaa;": "\u29A8",
  "&angmsdab;": "\u29A9",
  "&angmsdac;": "\u29AA",
  "&angmsdad;": "\u29AB",
  "&angmsdae;": "\u29AC",
  "&angmsdaf;": "\u29AD",
  "&angmsdag;": "\u29AE",
  "&angmsdah;": "\u29AF",
  "&angrt;": "\u221F",
  "&angrtvb;": "\u22BE",
  "&angrtvbd;": "\u299D",
  "&angsph;": "\u2222",
  "&angst;": "\xC5",
  "&angzarr;": "\u237C",
  "&aogon;": "\u0105",
  "&aopf;": "\u{1D552}",
  "&ap;": "\u2248",
  "&apE;": "\u2A70",
  "&apacir;": "\u2A6F",
  "&ape;": "\u224A",
  "&apid;": "\u224B",
  "&apos;": "'",
  "&approx;": "\u2248",
  "&approxeq;": "\u224A",
  "&aring": "\xE5",
  "&aring;": "\xE5",
  "&ascr;": "\u{1D4B6}",
  "&ast;": "*",
  "&asymp;": "\u2248",
  "&asympeq;": "\u224D",
  "&atilde": "\xE3",
  "&atilde;": "\xE3",
  "&auml": "\xE4",
  "&auml;": "\xE4",
  "&awconint;": "\u2233",
  "&awint;": "\u2A11",
  "&bNot;": "\u2AED",
  "&backcong;": "\u224C",
  "&backepsilon;": "\u03F6",
  "&backprime;": "\u2035",
  "&backsim;": "\u223D",
  "&backsimeq;": "\u22CD",
  "&barvee;": "\u22BD",
  "&barwed;": "\u2305",
  "&barwedge;": "\u2305",
  "&bbrk;": "\u23B5",
  "&bbrktbrk;": "\u23B6",
  "&bcong;": "\u224C",
  "&bcy;": "\u0431",
  "&bdquo;": "\u201E",
  "&becaus;": "\u2235",
  "&because;": "\u2235",
  "&bemptyv;": "\u29B0",
  "&bepsi;": "\u03F6",
  "&bernou;": "\u212C",
  "&beta;": "\u03B2",
  "&beth;": "\u2136",
  "&between;": "\u226C",
  "&bfr;": "\u{1D51F}",
  "&bigcap;": "\u22C2",
  "&bigcirc;": "\u25EF",
  "&bigcup;": "\u22C3",
  "&bigodot;": "\u2A00",
  "&bigoplus;": "\u2A01",
  "&bigotimes;": "\u2A02",
  "&bigsqcup;": "\u2A06",
  "&bigstar;": "\u2605",
  "&bigtriangledown;": "\u25BD",
  "&bigtriangleup;": "\u25B3",
  "&biguplus;": "\u2A04",
  "&bigvee;": "\u22C1",
  "&bigwedge;": "\u22C0",
  "&bkarow;": "\u290D",
  "&blacklozenge;": "\u29EB",
  "&blacksquare;": "\u25AA",
  "&blacktriangle;": "\u25B4",
  "&blacktriangledown;": "\u25BE",
  "&blacktriangleleft;": "\u25C2",
  "&blacktriangleright;": "\u25B8",
  "&blank;": "\u2423",
  "&blk12;": "\u2592",
  "&blk14;": "\u2591",
  "&blk34;": "\u2593",
  "&block;": "\u2588",
  "&bne;": "=\u20E5",
  "&bnequiv;": "\u2261\u20E5",
  "&bnot;": "\u2310",
  "&bopf;": "\u{1D553}",
  "&bot;": "\u22A5",
  "&bottom;": "\u22A5",
  "&bowtie;": "\u22C8",
  "&boxDL;": "\u2557",
  "&boxDR;": "\u2554",
  "&boxDl;": "\u2556",
  "&boxDr;": "\u2553",
  "&boxH;": "\u2550",
  "&boxHD;": "\u2566",
  "&boxHU;": "\u2569",
  "&boxHd;": "\u2564",
  "&boxHu;": "\u2567",
  "&boxUL;": "\u255D",
  "&boxUR;": "\u255A",
  "&boxUl;": "\u255C",
  "&boxUr;": "\u2559",
  "&boxV;": "\u2551",
  "&boxVH;": "\u256C",
  "&boxVL;": "\u2563",
  "&boxVR;": "\u2560",
  "&boxVh;": "\u256B",
  "&boxVl;": "\u2562",
  "&boxVr;": "\u255F",
  "&boxbox;": "\u29C9",
  "&boxdL;": "\u2555",
  "&boxdR;": "\u2552",
  "&boxdl;": "\u2510",
  "&boxdr;": "\u250C",
  "&boxh;": "\u2500",
  "&boxhD;": "\u2565",
  "&boxhU;": "\u2568",
  "&boxhd;": "\u252C",
  "&boxhu;": "\u2534",
  "&boxminus;": "\u229F",
  "&boxplus;": "\u229E",
  "&boxtimes;": "\u22A0",
  "&boxuL;": "\u255B",
  "&boxuR;": "\u2558",
  "&boxul;": "\u2518",
  "&boxur;": "\u2514",
  "&boxv;": "\u2502",
  "&boxvH;": "\u256A",
  "&boxvL;": "\u2561",
  "&boxvR;": "\u255E",
  "&boxvh;": "\u253C",
  "&boxvl;": "\u2524",
  "&boxvr;": "\u251C",
  "&bprime;": "\u2035",
  "&breve;": "\u02D8",
  "&brvbar": "\xA6",
  "&brvbar;": "\xA6",
  "&bscr;": "\u{1D4B7}",
  "&bsemi;": "\u204F",
  "&bsim;": "\u223D",
  "&bsime;": "\u22CD",
  "&bsol;": "\\",
  "&bsolb;": "\u29C5",
  "&bsolhsub;": "\u27C8",
  "&bull;": "\u2022",
  "&bullet;": "\u2022",
  "&bump;": "\u224E",
  "&bumpE;": "\u2AAE",
  "&bumpe;": "\u224F",
  "&bumpeq;": "\u224F",
  "&cacute;": "\u0107",
  "&cap;": "\u2229",
  "&capand;": "\u2A44",
  "&capbrcup;": "\u2A49",
  "&capcap;": "\u2A4B",
  "&capcup;": "\u2A47",
  "&capdot;": "\u2A40",
  "&caps;": "\u2229\uFE00",
  "&caret;": "\u2041",
  "&caron;": "\u02C7",
  "&ccaps;": "\u2A4D",
  "&ccaron;": "\u010D",
  "&ccedil": "\xE7",
  "&ccedil;": "\xE7",
  "&ccirc;": "\u0109",
  "&ccups;": "\u2A4C",
  "&ccupssm;": "\u2A50",
  "&cdot;": "\u010B",
  "&cedil": "\xB8",
  "&cedil;": "\xB8",
  "&cemptyv;": "\u29B2",
  "&cent": "\xA2",
  "&cent;": "\xA2",
  "&centerdot;": "\xB7",
  "&cfr;": "\u{1D520}",
  "&chcy;": "\u0447",
  "&check;": "\u2713",
  "&checkmark;": "\u2713",
  "&chi;": "\u03C7",
  "&cir;": "\u25CB",
  "&cirE;": "\u29C3",
  "&circ;": "\u02C6",
  "&circeq;": "\u2257",
  "&circlearrowleft;": "\u21BA",
  "&circlearrowright;": "\u21BB",
  "&circledR;": "\xAE",
  "&circledS;": "\u24C8",
  "&circledast;": "\u229B",
  "&circledcirc;": "\u229A",
  "&circleddash;": "\u229D",
  "&cire;": "\u2257",
  "&cirfnint;": "\u2A10",
  "&cirmid;": "\u2AEF",
  "&cirscir;": "\u29C2",
  "&clubs;": "\u2663",
  "&clubsuit;": "\u2663",
  "&colon;": ":",
  "&colone;": "\u2254",
  "&coloneq;": "\u2254",
  "&comma;": ",",
  "&commat;": "@",
  "&comp;": "\u2201",
  "&compfn;": "\u2218",
  "&complement;": "\u2201",
  "&complexes;": "\u2102",
  "&cong;": "\u2245",
  "&congdot;": "\u2A6D",
  "&conint;": "\u222E",
  "&copf;": "\u{1D554}",
  "&coprod;": "\u2210",
  "&copy": "\xA9",
  "&copy;": "\xA9",
  "&copysr;": "\u2117",
  "&crarr;": "\u21B5",
  "&cross;": "\u2717",
  "&cscr;": "\u{1D4B8}",
  "&csub;": "\u2ACF",
  "&csube;": "\u2AD1",
  "&csup;": "\u2AD0",
  "&csupe;": "\u2AD2",
  "&ctdot;": "\u22EF",
  "&cudarrl;": "\u2938",
  "&cudarrr;": "\u2935",
  "&cuepr;": "\u22DE",
  "&cuesc;": "\u22DF",
  "&cularr;": "\u21B6",
  "&cularrp;": "\u293D",
  "&cup;": "\u222A",
  "&cupbrcap;": "\u2A48",
  "&cupcap;": "\u2A46",
  "&cupcup;": "\u2A4A",
  "&cupdot;": "\u228D",
  "&cupor;": "\u2A45",
  "&cups;": "\u222A\uFE00",
  "&curarr;": "\u21B7",
  "&curarrm;": "\u293C",
  "&curlyeqprec;": "\u22DE",
  "&curlyeqsucc;": "\u22DF",
  "&curlyvee;": "\u22CE",
  "&curlywedge;": "\u22CF",
  "&curren": "\xA4",
  "&curren;": "\xA4",
  "&curvearrowleft;": "\u21B6",
  "&curvearrowright;": "\u21B7",
  "&cuvee;": "\u22CE",
  "&cuwed;": "\u22CF",
  "&cwconint;": "\u2232",
  "&cwint;": "\u2231",
  "&cylcty;": "\u232D",
  "&dArr;": "\u21D3",
  "&dHar;": "\u2965",
  "&dagger;": "\u2020",
  "&daleth;": "\u2138",
  "&darr;": "\u2193",
  "&dash;": "\u2010",
  "&dashv;": "\u22A3",
  "&dbkarow;": "\u290F",
  "&dblac;": "\u02DD",
  "&dcaron;": "\u010F",
  "&dcy;": "\u0434",
  "&dd;": "\u2146",
  "&ddagger;": "\u2021",
  "&ddarr;": "\u21CA",
  "&ddotseq;": "\u2A77",
  "&deg": "\xB0",
  "&deg;": "\xB0",
  "&delta;": "\u03B4",
  "&demptyv;": "\u29B1",
  "&dfisht;": "\u297F",
  "&dfr;": "\u{1D521}",
  "&dharl;": "\u21C3",
  "&dharr;": "\u21C2",
  "&diam;": "\u22C4",
  "&diamond;": "\u22C4",
  "&diamondsuit;": "\u2666",
  "&diams;": "\u2666",
  "&die;": "\xA8",
  "&digamma;": "\u03DD",
  "&disin;": "\u22F2",
  "&div;": "\xF7",
  "&divide": "\xF7",
  "&divide;": "\xF7",
  "&divideontimes;": "\u22C7",
  "&divonx;": "\u22C7",
  "&djcy;": "\u0452",
  "&dlcorn;": "\u231E",
  "&dlcrop;": "\u230D",
  "&dollar;": "$",
  "&dopf;": "\u{1D555}",
  "&dot;": "\u02D9",
  "&doteq;": "\u2250",
  "&doteqdot;": "\u2251",
  "&dotminus;": "\u2238",
  "&dotplus;": "\u2214",
  "&dotsquare;": "\u22A1",
  "&doublebarwedge;": "\u2306",
  "&downarrow;": "\u2193",
  "&downdownarrows;": "\u21CA",
  "&downharpoonleft;": "\u21C3",
  "&downharpoonright;": "\u21C2",
  "&drbkarow;": "\u2910",
  "&drcorn;": "\u231F",
  "&drcrop;": "\u230C",
  "&dscr;": "\u{1D4B9}",
  "&dscy;": "\u0455",
  "&dsol;": "\u29F6",
  "&dstrok;": "\u0111",
  "&dtdot;": "\u22F1",
  "&dtri;": "\u25BF",
  "&dtrif;": "\u25BE",
  "&duarr;": "\u21F5",
  "&duhar;": "\u296F",
  "&dwangle;": "\u29A6",
  "&dzcy;": "\u045F",
  "&dzigrarr;": "\u27FF",
  "&eDDot;": "\u2A77",
  "&eDot;": "\u2251",
  "&eacute": "\xE9",
  "&eacute;": "\xE9",
  "&easter;": "\u2A6E",
  "&ecaron;": "\u011B",
  "&ecir;": "\u2256",
  "&ecirc": "\xEA",
  "&ecirc;": "\xEA",
  "&ecolon;": "\u2255",
  "&ecy;": "\u044D",
  "&edot;": "\u0117",
  "&ee;": "\u2147",
  "&efDot;": "\u2252",
  "&efr;": "\u{1D522}",
  "&eg;": "\u2A9A",
  "&egrave": "\xE8",
  "&egrave;": "\xE8",
  "&egs;": "\u2A96",
  "&egsdot;": "\u2A98",
  "&el;": "\u2A99",
  "&elinters;": "\u23E7",
  "&ell;": "\u2113",
  "&els;": "\u2A95",
  "&elsdot;": "\u2A97",
  "&emacr;": "\u0113",
  "&empty;": "\u2205",
  "&emptyset;": "\u2205",
  "&emptyv;": "\u2205",
  "&emsp13;": "\u2004",
  "&emsp14;": "\u2005",
  "&emsp;": "\u2003",
  "&eng;": "\u014B",
  "&ensp;": "\u2002",
  "&eogon;": "\u0119",
  "&eopf;": "\u{1D556}",
  "&epar;": "\u22D5",
  "&eparsl;": "\u29E3",
  "&eplus;": "\u2A71",
  "&epsi;": "\u03B5",
  "&epsilon;": "\u03B5",
  "&epsiv;": "\u03F5",
  "&eqcirc;": "\u2256",
  "&eqcolon;": "\u2255",
  "&eqsim;": "\u2242",
  "&eqslantgtr;": "\u2A96",
  "&eqslantless;": "\u2A95",
  "&equals;": "=",
  "&equest;": "\u225F",
  "&equiv;": "\u2261",
  "&equivDD;": "\u2A78",
  "&eqvparsl;": "\u29E5",
  "&erDot;": "\u2253",
  "&erarr;": "\u2971",
  "&escr;": "\u212F",
  "&esdot;": "\u2250",
  "&esim;": "\u2242",
  "&eta;": "\u03B7",
  "&eth": "\xF0",
  "&eth;": "\xF0",
  "&euml": "\xEB",
  "&euml;": "\xEB",
  "&euro;": "\u20AC",
  "&excl;": "!",
  "&exist;": "\u2203",
  "&expectation;": "\u2130",
  "&exponentiale;": "\u2147",
  "&fallingdotseq;": "\u2252",
  "&fcy;": "\u0444",
  "&female;": "\u2640",
  "&ffilig;": "\uFB03",
  "&fflig;": "\uFB00",
  "&ffllig;": "\uFB04",
  "&ffr;": "\u{1D523}",
  "&filig;": "\uFB01",
  "&fjlig;": "fj",
  "&flat;": "\u266D",
  "&fllig;": "\uFB02",
  "&fltns;": "\u25B1",
  "&fnof;": "\u0192",
  "&fopf;": "\u{1D557}",
  "&forall;": "\u2200",
  "&fork;": "\u22D4",
  "&forkv;": "\u2AD9",
  "&fpartint;": "\u2A0D",
  "&frac12": "\xBD",
  "&frac12;": "\xBD",
  "&frac13;": "\u2153",
  "&frac14": "\xBC",
  "&frac14;": "\xBC",
  "&frac15;": "\u2155",
  "&frac16;": "\u2159",
  "&frac18;": "\u215B",
  "&frac23;": "\u2154",
  "&frac25;": "\u2156",
  "&frac34": "\xBE",
  "&frac34;": "\xBE",
  "&frac35;": "\u2157",
  "&frac38;": "\u215C",
  "&frac45;": "\u2158",
  "&frac56;": "\u215A",
  "&frac58;": "\u215D",
  "&frac78;": "\u215E",
  "&frasl;": "\u2044",
  "&frown;": "\u2322",
  "&fscr;": "\u{1D4BB}",
  "&gE;": "\u2267",
  "&gEl;": "\u2A8C",
  "&gacute;": "\u01F5",
  "&gamma;": "\u03B3",
  "&gammad;": "\u03DD",
  "&gap;": "\u2A86",
  "&gbreve;": "\u011F",
  "&gcirc;": "\u011D",
  "&gcy;": "\u0433",
  "&gdot;": "\u0121",
  "&ge;": "\u2265",
  "&gel;": "\u22DB",
  "&geq;": "\u2265",
  "&geqq;": "\u2267",
  "&geqslant;": "\u2A7E",
  "&ges;": "\u2A7E",
  "&gescc;": "\u2AA9",
  "&gesdot;": "\u2A80",
  "&gesdoto;": "\u2A82",
  "&gesdotol;": "\u2A84",
  "&gesl;": "\u22DB\uFE00",
  "&gesles;": "\u2A94",
  "&gfr;": "\u{1D524}",
  "&gg;": "\u226B",
  "&ggg;": "\u22D9",
  "&gimel;": "\u2137",
  "&gjcy;": "\u0453",
  "&gl;": "\u2277",
  "&glE;": "\u2A92",
  "&gla;": "\u2AA5",
  "&glj;": "\u2AA4",
  "&gnE;": "\u2269",
  "&gnap;": "\u2A8A",
  "&gnapprox;": "\u2A8A",
  "&gne;": "\u2A88",
  "&gneq;": "\u2A88",
  "&gneqq;": "\u2269",
  "&gnsim;": "\u22E7",
  "&gopf;": "\u{1D558}",
  "&grave;": "`",
  "&gscr;": "\u210A",
  "&gsim;": "\u2273",
  "&gsime;": "\u2A8E",
  "&gsiml;": "\u2A90",
  "&gt": ">",
  "&gt;": ">",
  "&gtcc;": "\u2AA7",
  "&gtcir;": "\u2A7A",
  "&gtdot;": "\u22D7",
  "&gtlPar;": "\u2995",
  "&gtquest;": "\u2A7C",
  "&gtrapprox;": "\u2A86",
  "&gtrarr;": "\u2978",
  "&gtrdot;": "\u22D7",
  "&gtreqless;": "\u22DB",
  "&gtreqqless;": "\u2A8C",
  "&gtrless;": "\u2277",
  "&gtrsim;": "\u2273",
  "&gvertneqq;": "\u2269\uFE00",
  "&gvnE;": "\u2269\uFE00",
  "&hArr;": "\u21D4",
  "&hairsp;": "\u200A",
  "&half;": "\xBD",
  "&hamilt;": "\u210B",
  "&hardcy;": "\u044A",
  "&harr;": "\u2194",
  "&harrcir;": "\u2948",
  "&harrw;": "\u21AD",
  "&hbar;": "\u210F",
  "&hcirc;": "\u0125",
  "&hearts;": "\u2665",
  "&heartsuit;": "\u2665",
  "&hellip;": "\u2026",
  "&hercon;": "\u22B9",
  "&hfr;": "\u{1D525}",
  "&hksearow;": "\u2925",
  "&hkswarow;": "\u2926",
  "&hoarr;": "\u21FF",
  "&homtht;": "\u223B",
  "&hookleftarrow;": "\u21A9",
  "&hookrightarrow;": "\u21AA",
  "&hopf;": "\u{1D559}",
  "&horbar;": "\u2015",
  "&hscr;": "\u{1D4BD}",
  "&hslash;": "\u210F",
  "&hstrok;": "\u0127",
  "&hybull;": "\u2043",
  "&hyphen;": "\u2010",
  "&iacute": "\xED",
  "&iacute;": "\xED",
  "&ic;": "\u2063",
  "&icirc": "\xEE",
  "&icirc;": "\xEE",
  "&icy;": "\u0438",
  "&iecy;": "\u0435",
  "&iexcl": "\xA1",
  "&iexcl;": "\xA1",
  "&iff;": "\u21D4",
  "&ifr;": "\u{1D526}",
  "&igrave": "\xEC",
  "&igrave;": "\xEC",
  "&ii;": "\u2148",
  "&iiiint;": "\u2A0C",
  "&iiint;": "\u222D",
  "&iinfin;": "\u29DC",
  "&iiota;": "\u2129",
  "&ijlig;": "\u0133",
  "&imacr;": "\u012B",
  "&image;": "\u2111",
  "&imagline;": "\u2110",
  "&imagpart;": "\u2111",
  "&imath;": "\u0131",
  "&imof;": "\u22B7",
  "&imped;": "\u01B5",
  "&in;": "\u2208",
  "&incare;": "\u2105",
  "&infin;": "\u221E",
  "&infintie;": "\u29DD",
  "&inodot;": "\u0131",
  "&int;": "\u222B",
  "&intcal;": "\u22BA",
  "&integers;": "\u2124",
  "&intercal;": "\u22BA",
  "&intlarhk;": "\u2A17",
  "&intprod;": "\u2A3C",
  "&iocy;": "\u0451",
  "&iogon;": "\u012F",
  "&iopf;": "\u{1D55A}",
  "&iota;": "\u03B9",
  "&iprod;": "\u2A3C",
  "&iquest": "\xBF",
  "&iquest;": "\xBF",
  "&iscr;": "\u{1D4BE}",
  "&isin;": "\u2208",
  "&isinE;": "\u22F9",
  "&isindot;": "\u22F5",
  "&isins;": "\u22F4",
  "&isinsv;": "\u22F3",
  "&isinv;": "\u2208",
  "&it;": "\u2062",
  "&itilde;": "\u0129",
  "&iukcy;": "\u0456",
  "&iuml": "\xEF",
  "&iuml;": "\xEF",
  "&jcirc;": "\u0135",
  "&jcy;": "\u0439",
  "&jfr;": "\u{1D527}",
  "&jmath;": "\u0237",
  "&jopf;": "\u{1D55B}",
  "&jscr;": "\u{1D4BF}",
  "&jsercy;": "\u0458",
  "&jukcy;": "\u0454",
  "&kappa;": "\u03BA",
  "&kappav;": "\u03F0",
  "&kcedil;": "\u0137",
  "&kcy;": "\u043A",
  "&kfr;": "\u{1D528}",
  "&kgreen;": "\u0138",
  "&khcy;": "\u0445",
  "&kjcy;": "\u045C",
  "&kopf;": "\u{1D55C}",
  "&kscr;": "\u{1D4C0}",
  "&lAarr;": "\u21DA",
  "&lArr;": "\u21D0",
  "&lAtail;": "\u291B",
  "&lBarr;": "\u290E",
  "&lE;": "\u2266",
  "&lEg;": "\u2A8B",
  "&lHar;": "\u2962",
  "&lacute;": "\u013A",
  "&laemptyv;": "\u29B4",
  "&lagran;": "\u2112",
  "&lambda;": "\u03BB",
  "&lang;": "\u27E8",
  "&langd;": "\u2991",
  "&langle;": "\u27E8",
  "&lap;": "\u2A85",
  "&laquo": "\xAB",
  "&laquo;": "\xAB",
  "&larr;": "\u2190",
  "&larrb;": "\u21E4",
  "&larrbfs;": "\u291F",
  "&larrfs;": "\u291D",
  "&larrhk;": "\u21A9",
  "&larrlp;": "\u21AB",
  "&larrpl;": "\u2939",
  "&larrsim;": "\u2973",
  "&larrtl;": "\u21A2",
  "&lat;": "\u2AAB",
  "&latail;": "\u2919",
  "&late;": "\u2AAD",
  "&lates;": "\u2AAD\uFE00",
  "&lbarr;": "\u290C",
  "&lbbrk;": "\u2772",
  "&lbrace;": "{",
  "&lbrack;": "[",
  "&lbrke;": "\u298B",
  "&lbrksld;": "\u298F",
  "&lbrkslu;": "\u298D",
  "&lcaron;": "\u013E",
  "&lcedil;": "\u013C",
  "&lceil;": "\u2308",
  "&lcub;": "{",
  "&lcy;": "\u043B",
  "&ldca;": "\u2936",
  "&ldquo;": "\u201C",
  "&ldquor;": "\u201E",
  "&ldrdhar;": "\u2967",
  "&ldrushar;": "\u294B",
  "&ldsh;": "\u21B2",
  "&le;": "\u2264",
  "&leftarrow;": "\u2190",
  "&leftarrowtail;": "\u21A2",
  "&leftharpoondown;": "\u21BD",
  "&leftharpoonup;": "\u21BC",
  "&leftleftarrows;": "\u21C7",
  "&leftrightarrow;": "\u2194",
  "&leftrightarrows;": "\u21C6",
  "&leftrightharpoons;": "\u21CB",
  "&leftrightsquigarrow;": "\u21AD",
  "&leftthreetimes;": "\u22CB",
  "&leg;": "\u22DA",
  "&leq;": "\u2264",
  "&leqq;": "\u2266",
  "&leqslant;": "\u2A7D",
  "&les;": "\u2A7D",
  "&lescc;": "\u2AA8",
  "&lesdot;": "\u2A7F",
  "&lesdoto;": "\u2A81",
  "&lesdotor;": "\u2A83",
  "&lesg;": "\u22DA\uFE00",
  "&lesges;": "\u2A93",
  "&lessapprox;": "\u2A85",
  "&lessdot;": "\u22D6",
  "&lesseqgtr;": "\u22DA",
  "&lesseqqgtr;": "\u2A8B",
  "&lessgtr;": "\u2276",
  "&lesssim;": "\u2272",
  "&lfisht;": "\u297C",
  "&lfloor;": "\u230A",
  "&lfr;": "\u{1D529}",
  "&lg;": "\u2276",
  "&lgE;": "\u2A91",
  "&lhard;": "\u21BD",
  "&lharu;": "\u21BC",
  "&lharul;": "\u296A",
  "&lhblk;": "\u2584",
  "&ljcy;": "\u0459",
  "&ll;": "\u226A",
  "&llarr;": "\u21C7",
  "&llcorner;": "\u231E",
  "&llhard;": "\u296B",
  "&lltri;": "\u25FA",
  "&lmidot;": "\u0140",
  "&lmoust;": "\u23B0",
  "&lmoustache;": "\u23B0",
  "&lnE;": "\u2268",
  "&lnap;": "\u2A89",
  "&lnapprox;": "\u2A89",
  "&lne;": "\u2A87",
  "&lneq;": "\u2A87",
  "&lneqq;": "\u2268",
  "&lnsim;": "\u22E6",
  "&loang;": "\u27EC",
  "&loarr;": "\u21FD",
  "&lobrk;": "\u27E6",
  "&longleftarrow;": "\u27F5",
  "&longleftrightarrow;": "\u27F7",
  "&longmapsto;": "\u27FC",
  "&longrightarrow;": "\u27F6",
  "&looparrowleft;": "\u21AB",
  "&looparrowright;": "\u21AC",
  "&lopar;": "\u2985",
  "&lopf;": "\u{1D55D}",
  "&loplus;": "\u2A2D",
  "&lotimes;": "\u2A34",
  "&lowast;": "\u2217",
  "&lowbar;": "_",
  "&loz;": "\u25CA",
  "&lozenge;": "\u25CA",
  "&lozf;": "\u29EB",
  "&lpar;": "(",
  "&lparlt;": "\u2993",
  "&lrarr;": "\u21C6",
  "&lrcorner;": "\u231F",
  "&lrhar;": "\u21CB",
  "&lrhard;": "\u296D",
  "&lrm;": "\u200E",
  "&lrtri;": "\u22BF",
  "&lsaquo;": "\u2039",
  "&lscr;": "\u{1D4C1}",
  "&lsh;": "\u21B0",
  "&lsim;": "\u2272",
  "&lsime;": "\u2A8D",
  "&lsimg;": "\u2A8F",
  "&lsqb;": "[",
  "&lsquo;": "\u2018",
  "&lsquor;": "\u201A",
  "&lstrok;": "\u0142",
  "&lt": "<",
  "&lt;": "<",
  "&ltcc;": "\u2AA6",
  "&ltcir;": "\u2A79",
  "&ltdot;": "\u22D6",
  "&lthree;": "\u22CB",
  "&ltimes;": "\u22C9",
  "&ltlarr;": "\u2976",
  "&ltquest;": "\u2A7B",
  "&ltrPar;": "\u2996",
  "&ltri;": "\u25C3",
  "&ltrie;": "\u22B4",
  "&ltrif;": "\u25C2",
  "&lurdshar;": "\u294A",
  "&luruhar;": "\u2966",
  "&lvertneqq;": "\u2268\uFE00",
  "&lvnE;": "\u2268\uFE00",
  "&mDDot;": "\u223A",
  "&macr": "\xAF",
  "&macr;": "\xAF",
  "&male;": "\u2642",
  "&malt;": "\u2720",
  "&maltese;": "\u2720",
  "&map;": "\u21A6",
  "&mapsto;": "\u21A6",
  "&mapstodown;": "\u21A7",
  "&mapstoleft;": "\u21A4",
  "&mapstoup;": "\u21A5",
  "&marker;": "\u25AE",
  "&mcomma;": "\u2A29",
  "&mcy;": "\u043C",
  "&mdash;": "\u2014",
  "&measuredangle;": "\u2221",
  "&mfr;": "\u{1D52A}",
  "&mho;": "\u2127",
  "&micro": "\xB5",
  "&micro;": "\xB5",
  "&mid;": "\u2223",
  "&midast;": "*",
  "&midcir;": "\u2AF0",
  "&middot": "\xB7",
  "&middot;": "\xB7",
  "&minus;": "\u2212",
  "&minusb;": "\u229F",
  "&minusd;": "\u2238",
  "&minusdu;": "\u2A2A",
  "&mlcp;": "\u2ADB",
  "&mldr;": "\u2026",
  "&mnplus;": "\u2213",
  "&models;": "\u22A7",
  "&mopf;": "\u{1D55E}",
  "&mp;": "\u2213",
  "&mscr;": "\u{1D4C2}",
  "&mstpos;": "\u223E",
  "&mu;": "\u03BC",
  "&multimap;": "\u22B8",
  "&mumap;": "\u22B8",
  "&nGg;": "\u22D9\u0338",
  "&nGt;": "\u226B\u20D2",
  "&nGtv;": "\u226B\u0338",
  "&nLeftarrow;": "\u21CD",
  "&nLeftrightarrow;": "\u21CE",
  "&nLl;": "\u22D8\u0338",
  "&nLt;": "\u226A\u20D2",
  "&nLtv;": "\u226A\u0338",
  "&nRightarrow;": "\u21CF",
  "&nVDash;": "\u22AF",
  "&nVdash;": "\u22AE",
  "&nabla;": "\u2207",
  "&nacute;": "\u0144",
  "&nang;": "\u2220\u20D2",
  "&nap;": "\u2249",
  "&napE;": "\u2A70\u0338",
  "&napid;": "\u224B\u0338",
  "&napos;": "\u0149",
  "&napprox;": "\u2249",
  "&natur;": "\u266E",
  "&natural;": "\u266E",
  "&naturals;": "\u2115",
  "&nbsp": "\xA0",
  "&nbsp;": "\xA0",
  "&nbump;": "\u224E\u0338",
  "&nbumpe;": "\u224F\u0338",
  "&ncap;": "\u2A43",
  "&ncaron;": "\u0148",
  "&ncedil;": "\u0146",
  "&ncong;": "\u2247",
  "&ncongdot;": "\u2A6D\u0338",
  "&ncup;": "\u2A42",
  "&ncy;": "\u043D",
  "&ndash;": "\u2013",
  "&ne;": "\u2260",
  "&neArr;": "\u21D7",
  "&nearhk;": "\u2924",
  "&nearr;": "\u2197",
  "&nearrow;": "\u2197",
  "&nedot;": "\u2250\u0338",
  "&nequiv;": "\u2262",
  "&nesear;": "\u2928",
  "&nesim;": "\u2242\u0338",
  "&nexist;": "\u2204",
  "&nexists;": "\u2204",
  "&nfr;": "\u{1D52B}",
  "&ngE;": "\u2267\u0338",
  "&nge;": "\u2271",
  "&ngeq;": "\u2271",
  "&ngeqq;": "\u2267\u0338",
  "&ngeqslant;": "\u2A7E\u0338",
  "&nges;": "\u2A7E\u0338",
  "&ngsim;": "\u2275",
  "&ngt;": "\u226F",
  "&ngtr;": "\u226F",
  "&nhArr;": "\u21CE",
  "&nharr;": "\u21AE",
  "&nhpar;": "\u2AF2",
  "&ni;": "\u220B",
  "&nis;": "\u22FC",
  "&nisd;": "\u22FA",
  "&niv;": "\u220B",
  "&njcy;": "\u045A",
  "&nlArr;": "\u21CD",
  "&nlE;": "\u2266\u0338",
  "&nlarr;": "\u219A",
  "&nldr;": "\u2025",
  "&nle;": "\u2270",
  "&nleftarrow;": "\u219A",
  "&nleftrightarrow;": "\u21AE",
  "&nleq;": "\u2270",
  "&nleqq;": "\u2266\u0338",
  "&nleqslant;": "\u2A7D\u0338",
  "&nles;": "\u2A7D\u0338",
  "&nless;": "\u226E",
  "&nlsim;": "\u2274",
  "&nlt;": "\u226E",
  "&nltri;": "\u22EA",
  "&nltrie;": "\u22EC",
  "&nmid;": "\u2224",
  "&nopf;": "\u{1D55F}",
  "&not": "\xAC",
  "&not;": "\xAC",
  "&notin;": "\u2209",
  "&notinE;": "\u22F9\u0338",
  "&notindot;": "\u22F5\u0338",
  "&notinva;": "\u2209",
  "&notinvb;": "\u22F7",
  "&notinvc;": "\u22F6",
  "&notni;": "\u220C",
  "&notniva;": "\u220C",
  "&notnivb;": "\u22FE",
  "&notnivc;": "\u22FD",
  "&npar;": "\u2226",
  "&nparallel;": "\u2226",
  "&nparsl;": "\u2AFD\u20E5",
  "&npart;": "\u2202\u0338",
  "&npolint;": "\u2A14",
  "&npr;": "\u2280",
  "&nprcue;": "\u22E0",
  "&npre;": "\u2AAF\u0338",
  "&nprec;": "\u2280",
  "&npreceq;": "\u2AAF\u0338",
  "&nrArr;": "\u21CF",
  "&nrarr;": "\u219B",
  "&nrarrc;": "\u2933\u0338",
  "&nrarrw;": "\u219D\u0338",
  "&nrightarrow;": "\u219B",
  "&nrtri;": "\u22EB",
  "&nrtrie;": "\u22ED",
  "&nsc;": "\u2281",
  "&nsccue;": "\u22E1",
  "&nsce;": "\u2AB0\u0338",
  "&nscr;": "\u{1D4C3}",
  "&nshortmid;": "\u2224",
  "&nshortparallel;": "\u2226",
  "&nsim;": "\u2241",
  "&nsime;": "\u2244",
  "&nsimeq;": "\u2244",
  "&nsmid;": "\u2224",
  "&nspar;": "\u2226",
  "&nsqsube;": "\u22E2",
  "&nsqsupe;": "\u22E3",
  "&nsub;": "\u2284",
  "&nsubE;": "\u2AC5\u0338",
  "&nsube;": "\u2288",
  "&nsubset;": "\u2282\u20D2",
  "&nsubseteq;": "\u2288",
  "&nsubseteqq;": "\u2AC5\u0338",
  "&nsucc;": "\u2281",
  "&nsucceq;": "\u2AB0\u0338",
  "&nsup;": "\u2285",
  "&nsupE;": "\u2AC6\u0338",
  "&nsupe;": "\u2289",
  "&nsupset;": "\u2283\u20D2",
  "&nsupseteq;": "\u2289",
  "&nsupseteqq;": "\u2AC6\u0338",
  "&ntgl;": "\u2279",
  "&ntilde": "\xF1",
  "&ntilde;": "\xF1",
  "&ntlg;": "\u2278",
  "&ntriangleleft;": "\u22EA",
  "&ntrianglelefteq;": "\u22EC",
  "&ntriangleright;": "\u22EB",
  "&ntrianglerighteq;": "\u22ED",
  "&nu;": "\u03BD",
  "&num;": "#",
  "&numero;": "\u2116",
  "&numsp;": "\u2007",
  "&nvDash;": "\u22AD",
  "&nvHarr;": "\u2904",
  "&nvap;": "\u224D\u20D2",
  "&nvdash;": "\u22AC",
  "&nvge;": "\u2265\u20D2",
  "&nvgt;": ">\u20D2",
  "&nvinfin;": "\u29DE",
  "&nvlArr;": "\u2902",
  "&nvle;": "\u2264\u20D2",
  "&nvlt;": "<\u20D2",
  "&nvltrie;": "\u22B4\u20D2",
  "&nvrArr;": "\u2903",
  "&nvrtrie;": "\u22B5\u20D2",
  "&nvsim;": "\u223C\u20D2",
  "&nwArr;": "\u21D6",
  "&nwarhk;": "\u2923",
  "&nwarr;": "\u2196",
  "&nwarrow;": "\u2196",
  "&nwnear;": "\u2927",
  "&oS;": "\u24C8",
  "&oacute": "\xF3",
  "&oacute;": "\xF3",
  "&oast;": "\u229B",
  "&ocir;": "\u229A",
  "&ocirc": "\xF4",
  "&ocirc;": "\xF4",
  "&ocy;": "\u043E",
  "&odash;": "\u229D",
  "&odblac;": "\u0151",
  "&odiv;": "\u2A38",
  "&odot;": "\u2299",
  "&odsold;": "\u29BC",
  "&oelig;": "\u0153",
  "&ofcir;": "\u29BF",
  "&ofr;": "\u{1D52C}",
  "&ogon;": "\u02DB",
  "&ograve": "\xF2",
  "&ograve;": "\xF2",
  "&ogt;": "\u29C1",
  "&ohbar;": "\u29B5",
  "&ohm;": "\u03A9",
  "&oint;": "\u222E",
  "&olarr;": "\u21BA",
  "&olcir;": "\u29BE",
  "&olcross;": "\u29BB",
  "&oline;": "\u203E",
  "&olt;": "\u29C0",
  "&omacr;": "\u014D",
  "&omega;": "\u03C9",
  "&omicron;": "\u03BF",
  "&omid;": "\u29B6",
  "&ominus;": "\u2296",
  "&oopf;": "\u{1D560}",
  "&opar;": "\u29B7",
  "&operp;": "\u29B9",
  "&oplus;": "\u2295",
  "&or;": "\u2228",
  "&orarr;": "\u21BB",
  "&ord;": "\u2A5D",
  "&order;": "\u2134",
  "&orderof;": "\u2134",
  "&ordf": "\xAA",
  "&ordf;": "\xAA",
  "&ordm": "\xBA",
  "&ordm;": "\xBA",
  "&origof;": "\u22B6",
  "&oror;": "\u2A56",
  "&orslope;": "\u2A57",
  "&orv;": "\u2A5B",
  "&oscr;": "\u2134",
  "&oslash": "\xF8",
  "&oslash;": "\xF8",
  "&osol;": "\u2298",
  "&otilde": "\xF5",
  "&otilde;": "\xF5",
  "&otimes;": "\u2297",
  "&otimesas;": "\u2A36",
  "&ouml": "\xF6",
  "&ouml;": "\xF6",
  "&ovbar;": "\u233D",
  "&par;": "\u2225",
  "&para": "\xB6",
  "&para;": "\xB6",
  "&parallel;": "\u2225",
  "&parsim;": "\u2AF3",
  "&parsl;": "\u2AFD",
  "&part;": "\u2202",
  "&pcy;": "\u043F",
  "&percnt;": "%",
  "&period;": ".",
  "&permil;": "\u2030",
  "&perp;": "\u22A5",
  "&pertenk;": "\u2031",
  "&pfr;": "\u{1D52D}",
  "&phi;": "\u03C6",
  "&phiv;": "\u03D5",
  "&phmmat;": "\u2133",
  "&phone;": "\u260E",
  "&pi;": "\u03C0",
  "&pitchfork;": "\u22D4",
  "&piv;": "\u03D6",
  "&planck;": "\u210F",
  "&planckh;": "\u210E",
  "&plankv;": "\u210F",
  "&plus;": "+",
  "&plusacir;": "\u2A23",
  "&plusb;": "\u229E",
  "&pluscir;": "\u2A22",
  "&plusdo;": "\u2214",
  "&plusdu;": "\u2A25",
  "&pluse;": "\u2A72",
  "&plusmn": "\xB1",
  "&plusmn;": "\xB1",
  "&plussim;": "\u2A26",
  "&plustwo;": "\u2A27",
  "&pm;": "\xB1",
  "&pointint;": "\u2A15",
  "&popf;": "\u{1D561}",
  "&pound": "\xA3",
  "&pound;": "\xA3",
  "&pr;": "\u227A",
  "&prE;": "\u2AB3",
  "&prap;": "\u2AB7",
  "&prcue;": "\u227C",
  "&pre;": "\u2AAF",
  "&prec;": "\u227A",
  "&precapprox;": "\u2AB7",
  "&preccurlyeq;": "\u227C",
  "&preceq;": "\u2AAF",
  "&precnapprox;": "\u2AB9",
  "&precneqq;": "\u2AB5",
  "&precnsim;": "\u22E8",
  "&precsim;": "\u227E",
  "&prime;": "\u2032",
  "&primes;": "\u2119",
  "&prnE;": "\u2AB5",
  "&prnap;": "\u2AB9",
  "&prnsim;": "\u22E8",
  "&prod;": "\u220F",
  "&profalar;": "\u232E",
  "&profline;": "\u2312",
  "&profsurf;": "\u2313",
  "&prop;": "\u221D",
  "&propto;": "\u221D",
  "&prsim;": "\u227E",
  "&prurel;": "\u22B0",
  "&pscr;": "\u{1D4C5}",
  "&psi;": "\u03C8",
  "&puncsp;": "\u2008",
  "&qfr;": "\u{1D52E}",
  "&qint;": "\u2A0C",
  "&qopf;": "\u{1D562}",
  "&qprime;": "\u2057",
  "&qscr;": "\u{1D4C6}",
  "&quaternions;": "\u210D",
  "&quatint;": "\u2A16",
  "&quest;": "?",
  "&questeq;": "\u225F",
  "&quot": '"',
  "&quot;": '"',
  "&rAarr;": "\u21DB",
  "&rArr;": "\u21D2",
  "&rAtail;": "\u291C",
  "&rBarr;": "\u290F",
  "&rHar;": "\u2964",
  "&race;": "\u223D\u0331",
  "&racute;": "\u0155",
  "&radic;": "\u221A",
  "&raemptyv;": "\u29B3",
  "&rang;": "\u27E9",
  "&rangd;": "\u2992",
  "&range;": "\u29A5",
  "&rangle;": "\u27E9",
  "&raquo": "\xBB",
  "&raquo;": "\xBB",
  "&rarr;": "\u2192",
  "&rarrap;": "\u2975",
  "&rarrb;": "\u21E5",
  "&rarrbfs;": "\u2920",
  "&rarrc;": "\u2933",
  "&rarrfs;": "\u291E",
  "&rarrhk;": "\u21AA",
  "&rarrlp;": "\u21AC",
  "&rarrpl;": "\u2945",
  "&rarrsim;": "\u2974",
  "&rarrtl;": "\u21A3",
  "&rarrw;": "\u219D",
  "&ratail;": "\u291A",
  "&ratio;": "\u2236",
  "&rationals;": "\u211A",
  "&rbarr;": "\u290D",
  "&rbbrk;": "\u2773",
  "&rbrace;": "}",
  "&rbrack;": "]",
  "&rbrke;": "\u298C",
  "&rbrksld;": "\u298E",
  "&rbrkslu;": "\u2990",
  "&rcaron;": "\u0159",
  "&rcedil;": "\u0157",
  "&rceil;": "\u2309",
  "&rcub;": "}",
  "&rcy;": "\u0440",
  "&rdca;": "\u2937",
  "&rdldhar;": "\u2969",
  "&rdquo;": "\u201D",
  "&rdquor;": "\u201D",
  "&rdsh;": "\u21B3",
  "&real;": "\u211C",
  "&realine;": "\u211B",
  "&realpart;": "\u211C",
  "&reals;": "\u211D",
  "&rect;": "\u25AD",
  "&reg": "\xAE",
  "&reg;": "\xAE",
  "&rfisht;": "\u297D",
  "&rfloor;": "\u230B",
  "&rfr;": "\u{1D52F}",
  "&rhard;": "\u21C1",
  "&rharu;": "\u21C0",
  "&rharul;": "\u296C",
  "&rho;": "\u03C1",
  "&rhov;": "\u03F1",
  "&rightarrow;": "\u2192",
  "&rightarrowtail;": "\u21A3",
  "&rightharpoondown;": "\u21C1",
  "&rightharpoonup;": "\u21C0",
  "&rightleftarrows;": "\u21C4",
  "&rightleftharpoons;": "\u21CC",
  "&rightrightarrows;": "\u21C9",
  "&rightsquigarrow;": "\u219D",
  "&rightthreetimes;": "\u22CC",
  "&ring;": "\u02DA",
  "&risingdotseq;": "\u2253",
  "&rlarr;": "\u21C4",
  "&rlhar;": "\u21CC",
  "&rlm;": "\u200F",
  "&rmoust;": "\u23B1",
  "&rmoustache;": "\u23B1",
  "&rnmid;": "\u2AEE",
  "&roang;": "\u27ED",
  "&roarr;": "\u21FE",
  "&robrk;": "\u27E7",
  "&ropar;": "\u2986",
  "&ropf;": "\u{1D563}",
  "&roplus;": "\u2A2E",
  "&rotimes;": "\u2A35",
  "&rpar;": ")",
  "&rpargt;": "\u2994",
  "&rppolint;": "\u2A12",
  "&rrarr;": "\u21C9",
  "&rsaquo;": "\u203A",
  "&rscr;": "\u{1D4C7}",
  "&rsh;": "\u21B1",
  "&rsqb;": "]",
  "&rsquo;": "\u2019",
  "&rsquor;": "\u2019",
  "&rthree;": "\u22CC",
  "&rtimes;": "\u22CA",
  "&rtri;": "\u25B9",
  "&rtrie;": "\u22B5",
  "&rtrif;": "\u25B8",
  "&rtriltri;": "\u29CE",
  "&ruluhar;": "\u2968",
  "&rx;": "\u211E",
  "&sacute;": "\u015B",
  "&sbquo;": "\u201A",
  "&sc;": "\u227B",
  "&scE;": "\u2AB4",
  "&scap;": "\u2AB8",
  "&scaron;": "\u0161",
  "&sccue;": "\u227D",
  "&sce;": "\u2AB0",
  "&scedil;": "\u015F",
  "&scirc;": "\u015D",
  "&scnE;": "\u2AB6",
  "&scnap;": "\u2ABA",
  "&scnsim;": "\u22E9",
  "&scpolint;": "\u2A13",
  "&scsim;": "\u227F",
  "&scy;": "\u0441",
  "&sdot;": "\u22C5",
  "&sdotb;": "\u22A1",
  "&sdote;": "\u2A66",
  "&seArr;": "\u21D8",
  "&searhk;": "\u2925",
  "&searr;": "\u2198",
  "&searrow;": "\u2198",
  "&sect": "\xA7",
  "&sect;": "\xA7",
  "&semi;": ";",
  "&seswar;": "\u2929",
  "&setminus;": "\u2216",
  "&setmn;": "\u2216",
  "&sext;": "\u2736",
  "&sfr;": "\u{1D530}",
  "&sfrown;": "\u2322",
  "&sharp;": "\u266F",
  "&shchcy;": "\u0449",
  "&shcy;": "\u0448",
  "&shortmid;": "\u2223",
  "&shortparallel;": "\u2225",
  "&shy": "\xAD",
  "&shy;": "\xAD",
  "&sigma;": "\u03C3",
  "&sigmaf;": "\u03C2",
  "&sigmav;": "\u03C2",
  "&sim;": "\u223C",
  "&simdot;": "\u2A6A",
  "&sime;": "\u2243",
  "&simeq;": "\u2243",
  "&simg;": "\u2A9E",
  "&simgE;": "\u2AA0",
  "&siml;": "\u2A9D",
  "&simlE;": "\u2A9F",
  "&simne;": "\u2246",
  "&simplus;": "\u2A24",
  "&simrarr;": "\u2972",
  "&slarr;": "\u2190",
  "&smallsetminus;": "\u2216",
  "&smashp;": "\u2A33",
  "&smeparsl;": "\u29E4",
  "&smid;": "\u2223",
  "&smile;": "\u2323",
  "&smt;": "\u2AAA",
  "&smte;": "\u2AAC",
  "&smtes;": "\u2AAC\uFE00",
  "&softcy;": "\u044C",
  "&sol;": "/",
  "&solb;": "\u29C4",
  "&solbar;": "\u233F",
  "&sopf;": "\u{1D564}",
  "&spades;": "\u2660",
  "&spadesuit;": "\u2660",
  "&spar;": "\u2225",
  "&sqcap;": "\u2293",
  "&sqcaps;": "\u2293\uFE00",
  "&sqcup;": "\u2294",
  "&sqcups;": "\u2294\uFE00",
  "&sqsub;": "\u228F",
  "&sqsube;": "\u2291",
  "&sqsubset;": "\u228F",
  "&sqsubseteq;": "\u2291",
  "&sqsup;": "\u2290",
  "&sqsupe;": "\u2292",
  "&sqsupset;": "\u2290",
  "&sqsupseteq;": "\u2292",
  "&squ;": "\u25A1",
  "&square;": "\u25A1",
  "&squarf;": "\u25AA",
  "&squf;": "\u25AA",
  "&srarr;": "\u2192",
  "&sscr;": "\u{1D4C8}",
  "&ssetmn;": "\u2216",
  "&ssmile;": "\u2323",
  "&sstarf;": "\u22C6",
  "&star;": "\u2606",
  "&starf;": "\u2605",
  "&straightepsilon;": "\u03F5",
  "&straightphi;": "\u03D5",
  "&strns;": "\xAF",
  "&sub;": "\u2282",
  "&subE;": "\u2AC5",
  "&subdot;": "\u2ABD",
  "&sube;": "\u2286",
  "&subedot;": "\u2AC3",
  "&submult;": "\u2AC1",
  "&subnE;": "\u2ACB",
  "&subne;": "\u228A",
  "&subplus;": "\u2ABF",
  "&subrarr;": "\u2979",
  "&subset;": "\u2282",
  "&subseteq;": "\u2286",
  "&subseteqq;": "\u2AC5",
  "&subsetneq;": "\u228A",
  "&subsetneqq;": "\u2ACB",
  "&subsim;": "\u2AC7",
  "&subsub;": "\u2AD5",
  "&subsup;": "\u2AD3",
  "&succ;": "\u227B",
  "&succapprox;": "\u2AB8",
  "&succcurlyeq;": "\u227D",
  "&succeq;": "\u2AB0",
  "&succnapprox;": "\u2ABA",
  "&succneqq;": "\u2AB6",
  "&succnsim;": "\u22E9",
  "&succsim;": "\u227F",
  "&sum;": "\u2211",
  "&sung;": "\u266A",
  "&sup1": "\xB9",
  "&sup1;": "\xB9",
  "&sup2": "\xB2",
  "&sup2;": "\xB2",
  "&sup3": "\xB3",
  "&sup3;": "\xB3",
  "&sup;": "\u2283",
  "&supE;": "\u2AC6",
  "&supdot;": "\u2ABE",
  "&supdsub;": "\u2AD8",
  "&supe;": "\u2287",
  "&supedot;": "\u2AC4",
  "&suphsol;": "\u27C9",
  "&suphsub;": "\u2AD7",
  "&suplarr;": "\u297B",
  "&supmult;": "\u2AC2",
  "&supnE;": "\u2ACC",
  "&supne;": "\u228B",
  "&supplus;": "\u2AC0",
  "&supset;": "\u2283",
  "&supseteq;": "\u2287",
  "&supseteqq;": "\u2AC6",
  "&supsetneq;": "\u228B",
  "&supsetneqq;": "\u2ACC",
  "&supsim;": "\u2AC8",
  "&supsub;": "\u2AD4",
  "&supsup;": "\u2AD6",
  "&swArr;": "\u21D9",
  "&swarhk;": "\u2926",
  "&swarr;": "\u2199",
  "&swarrow;": "\u2199",
  "&swnwar;": "\u292A",
  "&szlig": "\xDF",
  "&szlig;": "\xDF",
  "&target;": "\u2316",
  "&tau;": "\u03C4",
  "&tbrk;": "\u23B4",
  "&tcaron;": "\u0165",
  "&tcedil;": "\u0163",
  "&tcy;": "\u0442",
  "&tdot;": "\u20DB",
  "&telrec;": "\u2315",
  "&tfr;": "\u{1D531}",
  "&there4;": "\u2234",
  "&therefore;": "\u2234",
  "&theta;": "\u03B8",
  "&thetasym;": "\u03D1",
  "&thetav;": "\u03D1",
  "&thickapprox;": "\u2248",
  "&thicksim;": "\u223C",
  "&thinsp;": "\u2009",
  "&thkap;": "\u2248",
  "&thksim;": "\u223C",
  "&thorn": "\xFE",
  "&thorn;": "\xFE",
  "&tilde;": "\u02DC",
  "&times": "\xD7",
  "&times;": "\xD7",
  "&timesb;": "\u22A0",
  "&timesbar;": "\u2A31",
  "&timesd;": "\u2A30",
  "&tint;": "\u222D",
  "&toea;": "\u2928",
  "&top;": "\u22A4",
  "&topbot;": "\u2336",
  "&topcir;": "\u2AF1",
  "&topf;": "\u{1D565}",
  "&topfork;": "\u2ADA",
  "&tosa;": "\u2929",
  "&tprime;": "\u2034",
  "&trade;": "\u2122",
  "&triangle;": "\u25B5",
  "&triangledown;": "\u25BF",
  "&triangleleft;": "\u25C3",
  "&trianglelefteq;": "\u22B4",
  "&triangleq;": "\u225C",
  "&triangleright;": "\u25B9",
  "&trianglerighteq;": "\u22B5",
  "&tridot;": "\u25EC",
  "&trie;": "\u225C",
  "&triminus;": "\u2A3A",
  "&triplus;": "\u2A39",
  "&trisb;": "\u29CD",
  "&tritime;": "\u2A3B",
  "&trpezium;": "\u23E2",
  "&tscr;": "\u{1D4C9}",
  "&tscy;": "\u0446",
  "&tshcy;": "\u045B",
  "&tstrok;": "\u0167",
  "&twixt;": "\u226C",
  "&twoheadleftarrow;": "\u219E",
  "&twoheadrightarrow;": "\u21A0",
  "&uArr;": "\u21D1",
  "&uHar;": "\u2963",
  "&uacute": "\xFA",
  "&uacute;": "\xFA",
  "&uarr;": "\u2191",
  "&ubrcy;": "\u045E",
  "&ubreve;": "\u016D",
  "&ucirc": "\xFB",
  "&ucirc;": "\xFB",
  "&ucy;": "\u0443",
  "&udarr;": "\u21C5",
  "&udblac;": "\u0171",
  "&udhar;": "\u296E",
  "&ufisht;": "\u297E",
  "&ufr;": "\u{1D532}",
  "&ugrave": "\xF9",
  "&ugrave;": "\xF9",
  "&uharl;": "\u21BF",
  "&uharr;": "\u21BE",
  "&uhblk;": "\u2580",
  "&ulcorn;": "\u231C",
  "&ulcorner;": "\u231C",
  "&ulcrop;": "\u230F",
  "&ultri;": "\u25F8",
  "&umacr;": "\u016B",
  "&uml": "\xA8",
  "&uml;": "\xA8",
  "&uogon;": "\u0173",
  "&uopf;": "\u{1D566}",
  "&uparrow;": "\u2191",
  "&updownarrow;": "\u2195",
  "&upharpoonleft;": "\u21BF",
  "&upharpoonright;": "\u21BE",
  "&uplus;": "\u228E",
  "&upsi;": "\u03C5",
  "&upsih;": "\u03D2",
  "&upsilon;": "\u03C5",
  "&upuparrows;": "\u21C8",
  "&urcorn;": "\u231D",
  "&urcorner;": "\u231D",
  "&urcrop;": "\u230E",
  "&uring;": "\u016F",
  "&urtri;": "\u25F9",
  "&uscr;": "\u{1D4CA}",
  "&utdot;": "\u22F0",
  "&utilde;": "\u0169",
  "&utri;": "\u25B5",
  "&utrif;": "\u25B4",
  "&uuarr;": "\u21C8",
  "&uuml": "\xFC",
  "&uuml;": "\xFC",
  "&uwangle;": "\u29A7",
  "&vArr;": "\u21D5",
  "&vBar;": "\u2AE8",
  "&vBarv;": "\u2AE9",
  "&vDash;": "\u22A8",
  "&vangrt;": "\u299C",
  "&varepsilon;": "\u03F5",
  "&varkappa;": "\u03F0",
  "&varnothing;": "\u2205",
  "&varphi;": "\u03D5",
  "&varpi;": "\u03D6",
  "&varpropto;": "\u221D",
  "&varr;": "\u2195",
  "&varrho;": "\u03F1",
  "&varsigma;": "\u03C2",
  "&varsubsetneq;": "\u228A\uFE00",
  "&varsubsetneqq;": "\u2ACB\uFE00",
  "&varsupsetneq;": "\u228B\uFE00",
  "&varsupsetneqq;": "\u2ACC\uFE00",
  "&vartheta;": "\u03D1",
  "&vartriangleleft;": "\u22B2",
  "&vartriangleright;": "\u22B3",
  "&vcy;": "\u0432",
  "&vdash;": "\u22A2",
  "&vee;": "\u2228",
  "&veebar;": "\u22BB",
  "&veeeq;": "\u225A",
  "&vellip;": "\u22EE",
  "&verbar;": "|",
  "&vert;": "|",
  "&vfr;": "\u{1D533}",
  "&vltri;": "\u22B2",
  "&vnsub;": "\u2282\u20D2",
  "&vnsup;": "\u2283\u20D2",
  "&vopf;": "\u{1D567}",
  "&vprop;": "\u221D",
  "&vrtri;": "\u22B3",
  "&vscr;": "\u{1D4CB}",
  "&vsubnE;": "\u2ACB\uFE00",
  "&vsubne;": "\u228A\uFE00",
  "&vsupnE;": "\u2ACC\uFE00",
  "&vsupne;": "\u228B\uFE00",
  "&vzigzag;": "\u299A",
  "&wcirc;": "\u0175",
  "&wedbar;": "\u2A5F",
  "&wedge;": "\u2227",
  "&wedgeq;": "\u2259",
  "&weierp;": "\u2118",
  "&wfr;": "\u{1D534}",
  "&wopf;": "\u{1D568}",
  "&wp;": "\u2118",
  "&wr;": "\u2240",
  "&wreath;": "\u2240",
  "&wscr;": "\u{1D4CC}",
  "&xcap;": "\u22C2",
  "&xcirc;": "\u25EF",
  "&xcup;": "\u22C3",
  "&xdtri;": "\u25BD",
  "&xfr;": "\u{1D535}",
  "&xhArr;": "\u27FA",
  "&xharr;": "\u27F7",
  "&xi;": "\u03BE",
  "&xlArr;": "\u27F8",
  "&xlarr;": "\u27F5",
  "&xmap;": "\u27FC",
  "&xnis;": "\u22FB",
  "&xodot;": "\u2A00",
  "&xopf;": "\u{1D569}",
  "&xoplus;": "\u2A01",
  "&xotime;": "\u2A02",
  "&xrArr;": "\u27F9",
  "&xrarr;": "\u27F6",
  "&xscr;": "\u{1D4CD}",
  "&xsqcup;": "\u2A06",
  "&xuplus;": "\u2A04",
  "&xutri;": "\u25B3",
  "&xvee;": "\u22C1",
  "&xwedge;": "\u22C0",
  "&yacute": "\xFD",
  "&yacute;": "\xFD",
  "&yacy;": "\u044F",
  "&ycirc;": "\u0177",
  "&ycy;": "\u044B",
  "&yen": "\xA5",
  "&yen;": "\xA5",
  "&yfr;": "\u{1D536}",
  "&yicy;": "\u0457",
  "&yopf;": "\u{1D56A}",
  "&yscr;": "\u{1D4CE}",
  "&yucy;": "\u044E",
  "&yuml": "\xFF",
  "&yuml;": "\xFF",
  "&zacute;": "\u017A",
  "&zcaron;": "\u017E",
  "&zcy;": "\u0437",
  "&zdot;": "\u017C",
  "&zeetrf;": "\u2128",
  "&zeta;": "\u03B6",
  "&zfr;": "\u{1D537}",
  "&zhcy;": "\u0436",
  "&zigrarr;": "\u21DD",
  "&zopf;": "\u{1D56B}",
  "&zscr;": "\u{1D4CF}",
  "&zwj;": "\u200D",
  "&zwnj;": "\u200C"
};

// ../../../home/claude/wt-scale/backend/node_modules/postal-mime/dist/esm/text-format.js
var C1_ENTITY_REPLACEMENTS = /* @__PURE__ */ new Map([
  [128, 8364],
  [130, 8218],
  [131, 402],
  [132, 8222],
  [133, 8230],
  [134, 8224],
  [135, 8225],
  [136, 710],
  [137, 8240],
  [138, 352],
  [139, 8249],
  [140, 338],
  [142, 381],
  [145, 8216],
  [146, 8217],
  [147, 8220],
  [148, 8221],
  [149, 8226],
  [150, 8211],
  [151, 8212],
  [152, 732],
  [153, 8482],
  [154, 353],
  [155, 8250],
  [156, 339],
  [158, 382],
  [159, 376]
]);
function decodeHTMLEntities(str) {
  return str.replace(/&(#\d+|#x[a-f0-9]+|[a-z]+\d*);?/gi, (match2, entity) => {
    if (typeof htmlEntities[match2] === "string") {
      return htmlEntities[match2];
    }
    if (entity.charAt(0) !== "#" || match2.charAt(match2.length - 1) !== ";") {
      return match2;
    }
    let codePoint;
    if (entity.charAt(1).toLowerCase() === "x") {
      codePoint = parseInt(entity.slice(2), 16);
    } else {
      codePoint = parseInt(entity.slice(1), 10);
    }
    let output = "";
    if (codePoint === 0 || codePoint >= 55296 && codePoint <= 57343 || codePoint > 1114111) {
      return "\uFFFD";
    }
    codePoint = C1_ENTITY_REPLACEMENTS.get(codePoint) ?? codePoint;
    if (codePoint > 65535) {
      codePoint -= 65536;
      output += String.fromCharCode(codePoint >>> 10 & 1023 | 55296);
      codePoint = 56320 | codePoint & 1023;
    }
    output += String.fromCharCode(codePoint);
    return output;
  });
}
var hexByte = (value) => value.toString(16).toUpperCase().padStart(2, "0");
function escapeHtml(str) {
  return str.trim().replace(/[<>"'?&]/g, (c) => "&#x" + hexByte(c.charCodeAt(0)) + ";");
}
var MAILTO_UNSAFE = /[^A-Za-z0-9\-._~!$'()*+,;:@]+/g;
var PERCENT_ENCODED = Array.from({ length: 256 }, (_, byte) => "%" + hexByte(byte));
function encodeMailto(address) {
  return address.replace(MAILTO_UNSAFE, (run) => Array.from(textEncoder.encode(run), (byte) => PERCENT_ENCODED[byte]).join(""));
}
function textToHtml(str) {
  let html = escapeHtml(str).replace(/\n/g, "<br />");
  return "<div>" + html + "</div>";
}
function createFinder(str, regex) {
  let searchedFrom = Infinity;
  let found = null;
  return (pos) => {
    if (pos < searchedFrom || found && pos > found.index) {
      regex.lastIndex = pos;
      found = regex.exec(str);
      searchedFrom = pos;
    }
    return found;
  };
}
function throughLastTag(str, process) {
  const end = str.lastIndexOf(">") + 1;
  return process(str.slice(0, end)) + str.slice(end);
}
function replaceClosedTags(str, pattern, replacement) {
  return throughLastTag(str, (head) => head.replace(pattern, replacement));
}
function replaceTags(str, prefix, pattern, replacement) {
  const parts = [];
  let copied = 0;
  let searchFrom = 0;
  while (true) {
    prefix.lastIndex = searchFrom;
    const candidate = prefix.exec(str);
    if (!candidate) {
      break;
    }
    const start = candidate.index;
    const gt = str.indexOf(">", start);
    if (gt < 0) {
      break;
    }
    pattern.lastIndex = start;
    const match2 = pattern.exec(str);
    if (!match2) {
      searchFrom = gt + 1;
      continue;
    }
    parts.push(str.slice(copied, start), replacement(...match2));
    copied = searchFrom = start + match2[0].length;
  }
  parts.push(str.slice(copied));
  return parts.join("");
}
function replaceBlocks(str, open, openToGt, close, closeToGt, replacement) {
  const nextGt = createFinder(str, />/g);
  const nextClose = createFinder(str, close);
  const parts = [];
  let copied = 0;
  let searchFrom = 0;
  while (true) {
    open.lastIndex = searchFrom;
    const opener = open.exec(str);
    if (!opener) {
      break;
    }
    const start = opener.index;
    searchFrom = start + 1;
    let from = start + opener[0].length;
    if (openToGt) {
      const gt = nextGt(from);
      if (!gt) {
        break;
      }
      from = gt.index + 1;
    }
    const closer = nextClose(from);
    if (!closer) {
      break;
    }
    let end = closer.index + closer[0].length;
    if (closeToGt) {
      const gt = nextGt(end);
      if (!gt) {
        break;
      }
      end = gt.index + 1;
    }
    parts.push(str.slice(copied, start), replacement);
    copied = searchFrom = end;
  }
  parts.push(str.slice(copied));
  return parts.join("");
}
function stripThroughLastTag(str, prefix) {
  const limit = str.lastIndexOf(">");
  let last = -1;
  prefix.lastIndex = 0;
  let match2;
  while ((match2 = prefix.exec(str)) && match2.index < limit) {
    last = match2.index;
  }
  return last < 0 ? str : str.slice(str.indexOf(">", last) + 1);
}
function stripFromFirstTag(str, prefix) {
  prefix.lastIndex = 0;
  const match2 = prefix.exec(str);
  return match2 && match2.index < str.lastIndexOf(">") ? str.slice(0, match2.index) : str;
}
function htmlToText2(str) {
  str = str.replace(/\r\n|[\n\r\u2028\u2029]/g, "");
  str = replaceBlocks(str, /<!--/g, false, /-->/g, false, " ");
  str = replaceClosedTags(str, /<br\b[^>]*>/gi, "\n");
  str = replaceClosedTags(str, /<\/?(p|div|table|tr|td|th)\b[^>]*>/gi, "\n\n");
  str = replaceBlocks(str, /<script\b/gi, true, /<\/script\b/gi, true, " ");
  str = replaceBlocks(str, /<style\b/gi, true, /<\/style\b/gi, true, " ");
  str = stripThroughLastTag(str, /<body\b/gi);
  str = stripThroughLastTag(str, /<\/head\b/gi);
  str = stripThroughLastTag(str, /<!doctype\b/gi);
  str = stripFromFirstTag(str, /<\/body\b/gi);
  str = stripFromFirstTag(str, /<\/html\b/gi);
  str = throughLastTag(str, (head) => replaceTags(head, /<a\b/gi, /<a\b[^>]*href\s*=\s*["']?([^\s"']+)[^>]*>/iy, (match2, href) => ` (${href}) `));
  str = replaceClosedTags(str, /<\/?(span|em|i|strong|b|u|a)\b[^>]*>/gi, "");
  str = replaceTags(str, /<li\b/gi, /<li\b[^>]*>[\n\u0001\s]*/iy, () => "* ");
  str = replaceClosedTags(str, /<hr\b[^>]*>/g, "\n-------------\n");
  str = replaceClosedTags(str, /<[^>]*>/g, " ");
  str = str.replace(/\u0001/g, "\n").replace(/[ \t]+/g, " ").replace(/^\s+$/gm, "").replace(/\n\n+/g, "\n\n").replace(/^\n+/, "\n").replace(/\n+$/, "\n");
  str = decodeHTMLEntities(str);
  return str;
}
var dateFormatter = null;
function formatDate(date) {
  if (typeof Intl === "undefined") {
    return date;
  }
  const parsed = new Date(date);
  if (isNaN(parsed.getTime())) {
    return date;
  }
  dateFormatter ??= new Intl.DateTimeFormat("default", {
    year: "numeric",
    month: "numeric",
    day: "numeric",
    hour: "numeric",
    minute: "numeric",
    second: "numeric",
    hour12: false
  });
  return dateFormatter.format(parsed);
}
function formatTextAddress(address) {
  return (address.name ? [address.name, `<${address.address}>`] : [address.address]).join(" ");
}
function formatTextAddresses(addresses) {
  let parts = [];
  let processAddress = (address, partCounter) => {
    if (partCounter) {
      parts.push(", ");
    }
    if (address.group) {
      let groupStart = `${address.name}:`;
      let groupEnd = `;`;
      parts.push(groupStart);
      address.group.forEach(processAddress);
      parts.push(groupEnd);
    } else {
      parts.push(formatTextAddress(address));
    }
  };
  addresses.forEach(processAddress);
  return parts.join("");
}
function formatHtmlAddress(address) {
  return `<a href="mailto:${escapeHtml(encodeMailto(address.address))}" class="postal-email-address">${escapeHtml(address.name || `<${address.address}>`)}</a>`;
}
function formatHtmlAddresses(addresses) {
  let parts = [];
  let processAddress = (address, partCounter) => {
    if (partCounter) {
      parts.push('<span class="postal-email-address-separator">, </span>');
    }
    if (address.group) {
      let groupStart = `<span class="postal-email-address-group">${escapeHtml(address.name)}:</span>`;
      let groupEnd = `<span class="postal-email-address-group">;</span>`;
      parts.push(groupStart);
      address.group.forEach(processAddress);
      parts.push(groupEnd);
    } else {
      parts.push(formatHtmlAddress(address));
    }
  };
  addresses.forEach(processAddress);
  return parts.join(" ");
}
function foldLines(str, lineLength, afterSpace) {
  str = (str || "").toString();
  lineLength = lineLength || 76;
  let pos = 0, len = str.length, result = "", line, match2;
  while (pos < len) {
    line = str.slice(pos, pos + lineLength);
    if (line.length < lineLength) {
      result += line;
      break;
    }
    if (match2 = line.match(/^[^\n\r]*(\r?\n|\r)/)) {
      line = match2[0];
      result += line;
      pos += line.length;
      continue;
    } else if ((match2 = line.match(/(\s+)[^\s]*$/)) && match2[0].length - (afterSpace ? (match2[1] || "").length : 0) < line.length) {
      line = line.slice(0, line.length - (match2[0].length - (afterSpace ? (match2[1] || "").length : 0)));
    } else if (match2 = str.slice(pos + line.length).match(/^[^\s]+(\s*)/)) {
      line = line + match2[0].slice(0, match2[0].length - (!afterSpace ? (match2[1] || "").length : 0));
    }
    result += line;
    pos += line.length;
    if (pos < len) {
      result += "\r\n";
    }
  }
  return result;
}
function formatTextHeader(message) {
  let rows = [];
  if (message.from) {
    rows.push({ key: "From", val: formatTextAddresses([message.from]) });
  }
  if (message.subject) {
    rows.push({ key: "Subject", val: message.subject });
  }
  if (message.date) {
    rows.push({ key: "Date", val: formatDate(message.date) });
  }
  if (message.to && message.to.length) {
    rows.push({ key: "To", val: formatTextAddresses(message.to) });
  }
  if (message.cc && message.cc.length) {
    rows.push({ key: "Cc", val: formatTextAddresses(message.cc) });
  }
  if (message.bcc && message.bcc.length) {
    rows.push({ key: "Bcc", val: formatTextAddresses(message.bcc) });
  }
  let maxKeyLength = rows.map((r) => r.key.length).reduce((acc, cur) => {
    return cur > acc ? cur : acc;
  }, 0);
  const lines = rows.flatMap((row) => {
    let sepLen = maxKeyLength - row.key.length;
    let prefix = `${row.key}: ${" ".repeat(sepLen)}`;
    let emptyPrefix = `${" ".repeat(row.key.length + 1)} ${" ".repeat(sepLen)}`;
    let foldedLines = foldLines(row.val, 80, true).split(/\r?\n/).map((line) => line.trim());
    return foldedLines.map((line, i) => `${i ? emptyPrefix : prefix}${line}`);
  });
  let maxLineLength = lines.map((r) => r.length).reduce((acc, cur) => {
    return cur > acc ? cur : acc;
  }, 0);
  let lineMarker = "-".repeat(maxLineLength);
  let template = `
${lineMarker}
${lines.join("\n")}
${lineMarker}
`;
  return template;
}
function formatHtmlHeader(message) {
  let rows = [];
  if (message.from) {
    rows.push(
      // through the plural formatter, because `From:` may hold RFC 5322 group syntax
      // and a group has no address of its own
      `<div class="postal-email-header-key">From</div><div class="postal-email-header-value">${formatHtmlAddresses([message.from])}</div>`
    );
  }
  if (message.subject) {
    rows.push(`<div class="postal-email-header-key">Subject</div><div class="postal-email-header-value postal-email-header-subject">${escapeHtml(message.subject)}</div>`);
  }
  if (message.date) {
    rows.push(`<div class="postal-email-header-key">Date</div><div class="postal-email-header-value postal-email-header-date" data-date="${escapeHtml(message.date)}">${escapeHtml(formatDate(message.date))}</div>`);
  }
  if (message.to && message.to.length) {
    rows.push(`<div class="postal-email-header-key">To</div><div class="postal-email-header-value">${formatHtmlAddresses(message.to)}</div>`);
  }
  if (message.cc && message.cc.length) {
    rows.push(`<div class="postal-email-header-key">Cc</div><div class="postal-email-header-value">${formatHtmlAddresses(message.cc)}</div>`);
  }
  if (message.bcc && message.bcc.length) {
    rows.push(`<div class="postal-email-header-key">Bcc</div><div class="postal-email-header-value">${formatHtmlAddresses(message.bcc)}</div>`);
  }
  let template = `<div class="postal-email-header">${rows.length ? '<div class="postal-email-header-row">' : ""}${rows.join('</div>\n<div class="postal-email-header-row">')}${rows.length ? "</div>" : ""}</div>`;
  return template;
}

// ../../../home/claude/wt-scale/backend/node_modules/postal-mime/dist/esm/address-parser.js
var TOKEN_OPERATOR = 1;
var TOKEN_NO_BREAK = 2;
var TOKEN_DIRTY = 4;
var TOKEN_ESCAPES = 8;
var TOKEN_STARTS_ESCAPED = 16;
var TOKEN_CONTROL = 32;
var TokenList = class {
  constructor(str) {
    this.str = str;
    this.slots = new Int32Array(48);
    this.length = 0;
    this.cleaned = /* @__PURE__ */ new Map();
  }
  /**
   * Appends a token
   *
   * @param kind Kind and flags of the token
   * @param start Offset of its first character
   * @param end Offset just past its last character
   * @return Index of the token
   */
  push(kind, start, end) {
    if ((this.length + 1) * 3 > this.slots.length) {
      const grown = new Int32Array(this.slots.length * 2);
      grown.set(this.slots);
      this.slots = grown;
    }
    const at = this.length * 3;
    this.slots[at] = kind;
    this.slots[at + 1] = start;
    this.slots[at + 2] = end;
    return this.length++;
  }
  /**
   * Offset of the first character of a token that is part of its value. A text run that is
   * no plain slice of the field still spans the whitespace and control characters its value
   * is trimmed of.
   */
  contentStart(index2) {
    let start = this.slots[index2 * 3 + 1];
    const end = this.slots[index2 * 3 + 2];
    while (start < end && isDroppedCode(this.str.charCodeAt(start))) {
      start++;
    }
    return start;
  }
  /**
   * Offset just past the last character of a token that is part of its value
   */
  contentEnd(index2) {
    const start = this.slots[index2 * 3 + 1];
    let end = this.slots[index2 * 3 + 2];
    while (end > start && isDroppedCode(this.str.charCodeAt(end - 1))) {
      end--;
    }
    return end;
  }
  /**
   * The character of an operator token, an empty string for a text run
   */
  operatorAt(index2) {
    const at = index2 * 3;
    return this.slots[at] & TOKEN_OPERATOR ? this.str.charAt(this.slots[at + 1]) : "";
  }
  /**
   * Whether a token is an operator
   */
  isOperator(index2) {
    return (this.slots[index2 * 3] & TOKEN_OPERATOR) !== 0;
  }
  /**
   * Whether the next character continues the run of a token without whitespace in between
   */
  noBreak(index2) {
    return (this.slots[index2 * 3] & TOKEN_NO_BREAK) !== 0;
  }
  /**
   * Whether a control character was left out of the value of a token
   */
  hasControl(index2) {
    return (this.slots[index2 * 3] & TOKEN_CONTROL) !== 0;
  }
  /**
   * Value of a token
   */
  value(index2) {
    const cleaned = this.cleaned.get(index2);
    if (cleaned !== void 0) {
      return cleaned;
    }
    return this.str.slice(this.slots[index2 * 3 + 1], this.slots[index2 * 3 + 2]);
  }
};
var HAS_WHITESPACE = /\s/;
var QUOTED_LOCAL_ADDR = /^("(?:[^"\\]|\\[\s\S])*"@\S+)(?:\s+([\s\S]+))?$/;
var ADDR_SPEC = /^[^@\s]+@[^@\s]+$/;
var LITERAL_ADDR_SPEC = /^[^@\s]+@\[[^[\]\\\s]*\]$/;
var QUOTED_LOCAL_DOMAIN = /^@(?:[^@\s"]+|\[[^[\]\\\s]*\])$/;
function isAddrSpec(value) {
  return ADDR_SPEC.test(value) || LITERAL_ADDR_SPEC.test(value);
}
var LOOSE_ADDR_SPEC = /^[^@\s]+@\S+$/;
var LOOSE_TEXT_ADDR = /\s*\b[^@\s]+@[^\s]+\b\s*/y;
var DOMAIN_LITERAL_TAIL = /@(\[[^[\]\\]*\])$/;
function domainAt(address) {
  const literal = address.charAt(address.length - 1) === "]" ? DOMAIN_LITERAL_TAIL.exec(address) : null;
  return literal ? address.length - literal[1].length - 1 : address.lastIndexOf("@");
}
function quoteLocalPart(address) {
  const lastAt = domainAt(address);
  if (lastAt < 0) {
    return address;
  }
  const user = address.substring(0, lastAt);
  if (/^[^\s"(),:;<>@[\\\]]+$/.test(user) || /^"(?:[^"\\]|\\[\s\S])*"$/.test(user)) {
    return address;
  }
  return '"' + user.replace(/["\\]/g, "\\$&") + '"@' + address.substring(lastAt + 1);
}
function isSpaceCode(code) {
  return code === 32 || code >= 9 && code <= 13 || code === 160 || code === 5760 || code >= 8192 && code <= 8202 || code === 8232 || code === 8233 || code === 8239 || code === 8287 || code === 12288 || code === 65279;
}
function isFoldingSpaceCode(code) {
  return code === 32 || code === 9 || code === 13 || code === 10;
}
function isFoldingGap(str, from, to) {
  for (let i = from; i < to; i++) {
    if (!isFoldingSpaceCode(str.charCodeAt(i))) {
      return false;
    }
  }
  return true;
}
function isDroppedCode(code) {
  return code < 32 || code === 127 || isSpaceCode(code);
}
function isWordCode(code) {
  return code >= 48 && code <= 57 || code >= 65 && code <= 90 || code >= 97 && code <= 122 || code === 95;
}
function isBoundary(text, at) {
  return isWordCode(text.charCodeAt(at - 1)) !== isWordCode(text.charCodeAt(at));
}
function indexOfAt(text, from, to) {
  for (let i = from; i < to; i++) {
    if (text.charCodeAt(i) === 64) {
      return i;
    }
  }
  return -1;
}
var LEADING_QUOTED_STRING = /^"(?:[^"\\]|\\[\s\S])*"/;
function joinAtSpacing(value, at) {
  if (at < 0) {
    return value;
  }
  let start = at;
  while (start > 0 && isSpaceCode(value.charCodeAt(start - 1))) {
    start--;
  }
  let end = at + 1;
  while (end < value.length && isSpaceCode(value.charCodeAt(end))) {
    end++;
  }
  const joined = start === at && end === at + 1 ? value : value.slice(0, start) + "@" + value.slice(end);
  return joinDomainDotSpacing(joined, start);
}
var ASCII_ATEXT = new Uint8Array(128);
for (let code = 33; code < 127; code++) {
  ASCII_ATEXT[code] = '()<>[]:;@\\,."'.indexOf(String.fromCharCode(code)) < 0 ? 1 : 0;
}
function isAtextCode(code) {
  return code < 128 ? ASCII_ATEXT[code] === 1 : !isSpaceCode(code);
}
function joinDomainDotSpacing(value, at) {
  const len = value.length;
  let pos = at + 1;
  let spaced = false;
  for (; ; ) {
    const labelStart = pos;
    while (pos < len && isAtextCode(value.charCodeAt(pos))) {
      pos++;
    }
    if (pos === labelStart) {
      break;
    }
    let next = pos;
    while (next < len && isFoldingSpaceCode(value.charCodeAt(next))) {
      next++;
    }
    if (value.charCodeAt(next) !== 46) {
      break;
    }
    next++;
    while (next < len && isFoldingSpaceCode(value.charCodeAt(next))) {
      next++;
    }
    if (next >= len || !isAtextCode(value.charCodeAt(next))) {
      break;
    }
    spaced = spaced || next !== pos + 1;
    pos = next;
  }
  if (!spaced) {
    return value;
  }
  let domain = "";
  for (let k = at + 1; k < pos; k++) {
    if (!isFoldingSpaceCode(value.charCodeAt(k))) {
      domain += value.charAt(k);
    }
  }
  return value.slice(0, at + 1) + domain + value.slice(pos);
}
function collapseAtSpacing(value) {
  const quoted = LEADING_QUOTED_STRING.exec(value);
  if (quoted) {
    let at2 = quoted[0].length;
    while (at2 < value.length && isSpaceCode(value.charCodeAt(at2))) {
      at2++;
    }
    if (value.charAt(at2) === "@" && value.indexOf("@", at2 + 1) < 0) {
      return joinAtSpacing(value, at2);
    }
  }
  const at = value.indexOf("@");
  if (at < 0 || value.indexOf("@", at + 1) >= 0 || value.lastIndexOf('"') > at) {
    return value;
  }
  return joinAtSpacing(value, at);
}
function looseAddressStart(text) {
  const len = text.length;
  let pos = 0;
  while (pos < len) {
    while (pos < len && isSpaceCode(text.charCodeAt(pos))) {
      pos++;
    }
    if (pos >= len) {
      break;
    }
    const runStart = pos;
    let runEnd = pos;
    while (runEnd < len && !isSpaceCode(text.charCodeAt(runEnd))) {
      runEnd++;
    }
    let at = indexOfAt(text, runStart, runEnd);
    if (at >= 0) {
      let lastBoundary = -1;
      for (let k = runEnd; k > runStart; k--) {
        if (isBoundary(text, k)) {
          lastBoundary = k;
          break;
        }
      }
      let atomStart = runStart;
      while (lastBoundary >= 0 && at >= 0) {
        if (at > atomStart && runEnd > at + 1 && lastBoundary > at + 1) {
          for (let start = atomStart; start < at; start++) {
            if (isBoundary(text, start)) {
              if (start > runStart) {
                return start;
              }
              let padded = runStart;
              while (padded > 0 && isSpaceCode(text.charCodeAt(padded - 1))) {
                padded--;
              }
              return padded;
            }
          }
        }
        atomStart = at + 1;
        at = indexOfAt(text, atomStart, runEnd);
      }
    }
    pos = runEnd;
  }
  return -1;
}
function recoverAddrSpec(address, text) {
  address = collapseAtSpacing(address);
  if (!HAS_WHITESPACE.test(address)) {
    return { address, text };
  }
  let rest;
  const quoted = address.match(QUOTED_LOCAL_ADDR);
  if (quoted) {
    if (!quoted[2]) {
      return { address, text };
    }
    address = quoted[1];
    rest = [quoted[2]];
  } else {
    if (address.indexOf('"') >= 0) {
      return { address, text };
    }
    const parts = address.split(/\s+/);
    let addrIndex = parts.findIndex(isAddrSpec);
    if (addrIndex < 0) {
      addrIndex = parts.findIndex((part) => LOOSE_ADDR_SPEC.test(part));
    }
    if (addrIndex < 0) {
      return { address, text };
    }
    address = parts.splice(addrIndex, 1)[0];
    rest = parts;
  }
  return {
    address,
    text: [text, ...rest].filter((part) => part).join(" ")
  };
}
function stripAddressComments(address) {
  const comments = [];
  let result = "";
  let comment = "";
  let depth = 0;
  let closer = "";
  let lastChar = "";
  let pendingSpace = false;
  let firstChar = "";
  let quoteSeen = false;
  let routeEnd = -1;
  for (let i = 0, len = address.length; i < len; i++) {
    const chr = address.charAt(i);
    if (depth) {
      if (chr === "\\" && i < len - 1) {
        comment += address.charAt(++i);
      } else if (chr === "(") {
        depth++;
        comment += chr;
      } else if (chr === ")" && !--depth) {
        comments.push(comment.trim());
        comment = "";
        pendingSpace = lastChar !== "@";
      } else {
        comment += chr;
      }
      continue;
    }
    if (pendingSpace && chr !== "(") {
      pendingSpace = false;
      if (chr !== "@" && chr !== "<" && !isSpaceCode(address.charCodeAt(i))) {
        result += " ";
        lastChar = " ";
      }
    }
    if (closer) {
      if (chr === "\\" && closer === '"' && i < len - 1) {
        result += chr + address.charAt(++i);
        lastChar = address.charAt(i);
        continue;
      }
      if (chr === closer) {
        closer = "";
      }
    } else if (chr === '"') {
      closer = '"';
      quoteSeen = true;
    } else if (chr === ":" && routeEnd < 0 && firstChar === "@" && !quoteSeen) {
      routeEnd = result.length + 1;
    } else if (chr === "[") {
      closer = "]";
    } else if (chr === "(") {
      depth = 1;
      continue;
    } else if (chr === "<") {
      result = "";
      lastChar = "";
      comments.length = 0;
      firstChar = "";
      quoteSeen = false;
      routeEnd = -1;
      continue;
    }
    result += chr;
    lastChar = chr;
    if (!firstChar && !isSpaceCode(address.charCodeAt(i))) {
      firstChar = chr;
    }
  }
  if (routeEnd >= 0 && result.indexOf("@", routeEnd) >= 0) {
    result = result.slice(routeEnd);
  }
  if (depth) {
    comments.push(comment.trim());
  }
  return { address: result.trim(), comments: comments.filter((text) => text) };
}
function collectAddressParts(tokens, from, to) {
  let state = "text";
  let data = {
    address: [],
    comment: [],
    text: [],
    addressControl: [],
    textControl: [],
    textWasQuoted: [],
    // Track which text tokens came from inside quotes
    // For a text run that is a quoted local part followed by the unquoted '@' and domain
    // of an addr-spec, '"user"@example.com', the length of the local part, -1 otherwise
    quotedLocalAt: []
  };
  let lastTextPureQuoted = false;
  let lastTextHasAt = false;
  let lastTextOpen = false;
  let gapFrom = 0;
  let gapsFolding = true;
  let i;
  let insideQuotes = false;
  const lastChars = { address: "", comment: "", text: "" };
  for (i = from; i < to; i++) {
    const value = tokens.value(i);
    const prevOperator = i > from ? tokens.operatorAt(i - 1) : "";
    const prevNoBreak = i > from && tokens.noBreak(i - 1);
    if (tokens.isOperator(i)) {
      switch (value) {
        case "<":
          state = "address";
          insideQuotes = false;
          lastTextOpen = false;
          break;
        case "(":
          state = "comment";
          insideQuotes = false;
          gapsFolding = gapsFolding && isFoldingGap(tokens.str, gapFrom, tokens.contentStart(i));
          break;
        case '"':
          insideQuotes = !insideQuotes;
          state = "text";
          lastTextOpen = false;
          break;
        default:
          state = "text";
          insideQuotes = false;
          if (value !== ")") {
            lastTextOpen = false;
          } else {
            gapFrom = tokens.contentEnd(i);
          }
          break;
      }
    } else {
      const opensAfterEmptyQuotedString = prevOperator === '"' && prevNoBreak && i > from + 1 && tokens.operatorAt(i - 2) === '"';
      const secondAt = lastTextHasAt && prevOperator === ")" && value.indexOf("@") >= 0;
      const joinsDomain = !secondAt && lastTextOpen && lastTextHasAt && prevOperator === ")" && (lastChars.text === "." || value.charAt(0) === ".") && gapsFolding && isFoldingGap(tokens.str, gapFrom, tokens.contentStart(i));
      const joins = joinsDomain || !secondAt && prevNoBreak && data[state].length > 0 && (prevOperator !== ")" || lastChars[state] === "@" || value.charAt(0) === "@");
      if (joins) {
        const last = data[state].length - 1;
        if (state === "text" && !insideQuotes) {
          if (lastTextPureQuoted && value.charAt(0) === "@") {
            data.quotedLocalAt[last] = data.text[last].length;
          }
          lastTextPureQuoted = false;
        }
        data[state][last] += value;
        if (state === "text" && insideQuotes) {
          data.textWasQuoted[last] = true;
        }
        if (tokens.hasControl(i) && state !== "comment") {
          data[state === "text" ? "textControl" : "addressControl"][last] = true;
        }
      } else {
        data[state].push(value);
        if (state !== "comment") {
          data[state === "text" ? "textControl" : "addressControl"].push(tokens.hasControl(i));
        }
        if (state === "text") {
          data.textWasQuoted.push(insideQuotes || opensAfterEmptyQuotedString);
          data.quotedLocalAt.push(opensAfterEmptyQuotedString && value.charAt(0) === "@" ? 0 : -1);
          lastTextPureQuoted = insideQuotes;
        }
      }
      lastChars[state] = value.charAt(value.length - 1);
      if (state === "text") {
        lastTextHasAt = joins && lastTextHasAt || !insideQuotes && value.indexOf("@") >= 0;
        lastTextOpen = true;
        gapFrom = tokens.contentEnd(i);
        gapsFolding = true;
      }
    }
  }
  let textFromComment = false;
  if (!data.text.length && data.comment.length) {
    data.text = data.comment;
    data.textControl = data.comment.map(() => false);
    data.comment = [];
    textFromComment = true;
  }
  return { data, textFromComment };
}
function groupName(tokens, from, to) {
  return decodeWords(collectAddressParts(tokens, from, to).data.text.join(" "));
}
function _handleAddress(tokens, from, to) {
  const collected = collectAddressParts(tokens, from, to);
  const data = collected.data;
  let textFromComment = collected.textFromComment;
  let i;
  const addressComments = [];
  const addressParts = [];
  let addressControlled = false;
  data.address.forEach((part, index2) => {
    const stripped = stripAddressComments(part);
    for (const comment of stripped.comments) {
      addressComments.push(comment);
    }
    if (stripped.address) {
      if (!addressParts.length) {
        addressControlled = data.addressControl[index2];
      }
      addressParts.push(stripped.address);
    }
  });
  data.address = addressParts;
  if (!data.address.length && data.text.length && !textFromComment) {
    const candidates2 = data.text.map((part) => collapseAtSpacing(part));
    for (i = 0; i < data.text.length; i++) {
      const local = data.quotedLocalAt[i];
      const quotedLocal = data.textWasQuoted[i] && local >= 0 && QUOTED_LOCAL_DOMAIN.test(data.text[i].slice(local)) ? quoteLocalPart(data.text[i]) : "";
      if (quotedLocal || !data.textWasQuoted[i] && isAddrSpec(candidates2[i])) {
        data.address = [quotedLocal || candidates2[i]];
        addressControlled = data.textControl[i];
        data.text.splice(i, 1);
        data.textWasQuoted.splice(i, 1);
        data.quotedLocalAt.splice(i, 1);
        data.textControl.splice(i, 1);
        break;
      }
    }
    if (!data.address.length) {
      for (i = 0; i < data.text.length; i++) {
        if (!data.textWasQuoted[i]) {
          const part = candidates2[i];
          const start = looseAddressStart(part);
          if (start >= 0) {
            LOOSE_TEXT_ADDR.lastIndex = start;
            const match2 = LOOSE_TEXT_ADDR.exec(part);
            if (match2) {
              data.address = [match2[0].trim()];
              addressControlled = data.textControl[i];
              data.text[i] = (part.slice(0, start) + " " + part.slice(start + match2[0].length)).trim();
              break;
            }
          }
          data.text[i] = data.text[i].trim();
        }
      }
    }
  }
  if (!data.text.length && data.comment.length) {
    data.text = data.comment;
    data.comment = [];
  }
  if (data.address.length > 1) {
    data.text = data.text.concat(data.address.splice(1));
  }
  const addressFromQuotedText = !data.address.length && data.textWasQuoted.some((wasQuoted) => wasQuoted);
  let text = data.text.join(" ");
  let addressValue = data.address.join(" ");
  if (!addressValue && isEncodedWordsOnly(text.trim())) {
    return { address: "", name: decodeWords(text) };
  }
  if (addressFromQuotedText && text.indexOf("@") >= 0) {
    addressValue = quoteLocalPart(joinAtSpacing(text, domainAt(text)));
    addressControlled = data.textControl.some(Boolean);
    text = "";
  }
  ({ address: addressValue, text } = recoverAddrSpec(addressValue, text));
  if (!text && addressComments.length) {
    text = addressComments.join(" ");
    textFromComment = true;
  }
  let mailbox = addressValue || (textFromComment ? "" : text) || "";
  let rawName = text || addressValue || "";
  if (mailbox && (addressControlled || !addressValue && data.textControl.some(Boolean))) {
    if (rawName === mailbox) {
      rawName = "";
    }
    mailbox = "";
  }
  const address = {
    address: mailbox,
    name: decodeWords(rawName)
  };
  if (address.address === rawName || address.address === address.name) {
    if (address.address.match(/@/)) {
      address.name = "";
    } else {
      address.address = "";
    }
  }
  return address;
}
var Tokenizer = class {
  /**
   * @param str Address field string
   */
  constructor(str) {
    this.str = (str || "").toString();
    this.operatorCurrent = "";
    this.operatorExpecting = "";
    this.node = -1;
    this.escaped = false;
    this.inDomainLiteral = false;
    this.afterAt = false;
    this.inGroup = false;
    this.innerQuoted = false;
    this.innerComment = 0;
    this.innerLiteral = false;
    this.innerEscaped = false;
    this.list = new TokenList(this.str);
    this.operators = {
      '"': '"',
      "(": ")",
      "<": ">",
      ",": "",
      // A group is read in the same pass as the rest of the list, so its ':' only marks
      // where the name ends and its members are tokenized like any other address
      ":": "",
      // Semicolons are not a legal delimiter per the RFC2822 grammar other
      // than for terminating a group, but they are also not valid for any
      // other use in this context.  Given that some mail clients have
      // historically allowed the semicolon as a delimiter equivalent to the
      // comma in their UI, it makes sense to treat them the same as a comma
      // when used outside of a group.
      ";": ""
    };
  }
  /**
   * Tokenizes the original input string
   *
   * @return An array of operator|text tokens
   */
  tokenize() {
    const str = this.str;
    const len = str.length;
    for (let i = 0; i < len; i++) {
      this.checkChar(str.charAt(i), i);
    }
    this.closeText(len);
    const list2 = this.list;
    const slots = list2.slots;
    let kept = 0;
    for (let i = 0, count2 = list2.length; i < count2; i++) {
      const kind = slots[i * 3];
      let start = slots[i * 3 + 1];
      let end = slots[i * 3 + 2];
      if (kind & TOKEN_DIRTY) {
        const value = this.cleanValue(start, end, kind).trim();
        if (!value) {
          continue;
        }
        list2.cleaned.set(kept, value);
      } else if (!(kind & TOKEN_OPERATOR)) {
        while (start < end && isSpaceCode(str.charCodeAt(start))) {
          start++;
        }
        while (end > start && isSpaceCode(str.charCodeAt(end - 1))) {
          end--;
        }
        if (start === end) {
          continue;
        }
      }
      slots[kept * 3] = kind;
      slots[kept * 3 + 1] = start;
      slots[kept * 3 + 2] = end;
      kept++;
    }
    list2.length = kept;
    return list2;
  }
  /**
   * Ends the text run being collected, if there is one
   *
   * @param end Offset just past its last character
   */
  closeText(end) {
    if (this.node >= 0) {
      this.list.slots[this.node * 3 + 2] = end;
      this.node = -1;
    }
  }
  /**
   * Rebuilds the value of a text run that is no plain slice of the field, applying the
   * rules checkChar collects characters by: an escaping backslash is dropped, a line break
   * reads as a space and any other control character is left out
   *
   * @param start Offset of the first character of the run
   * @param end Offset just past its last character
   * @param kind Kind and flags of the run
   * @return Value of the run
   */
  cleanValue(start, end, kind) {
    const str = this.str;
    const escapes = (kind & TOKEN_ESCAPES) !== 0;
    let escaped = (kind & TOKEN_STARTS_ESCAPED) !== 0;
    let value = "";
    for (let i = start; i < end; i++) {
      const chr = str.charAt(i);
      if (escapes && !escaped && chr === "\\") {
        escaped = true;
        continue;
      }
      escaped = false;
      if (chr === "\n") {
        value += " ";
      } else if (chr.charCodeAt(0) >= 33 || chr === " " || chr === "	") {
        value += chr;
      }
    }
    return value;
  }
  /**
   * Checks if a character is an operator or text and acts accordingly
   *
   * @param chr Character from the address field
   * @param i Offset of the character in the field
   */
  checkChar(chr, i) {
    if (!this.escaped && !this.operatorExpecting) {
      if (!this.inDomainLiteral && chr === "[" && this.afterAt) {
        this.inDomainLiteral = true;
      } else if (this.inDomainLiteral && (chr === "]" || chr === "," || chr === ";")) {
        this.inDomainLiteral = false;
      }
    }
    let nested = false;
    if (this.operatorExpecting === ">") {
      nested = this.trackInner(chr);
      if (!nested && chr === ";" && this.inGroup) {
        this.closeText(i);
        this.operatorExpecting = "";
        this.resetInner();
      }
    } else if (this.operatorExpecting === ")" && !this.escaped) {
      if (chr === "(") {
        this.innerComment++;
      } else if (chr === ")" && this.innerComment) {
        this.innerComment--;
        nested = true;
      }
    }
    if (this.escaped) {
    } else if (chr === this.operatorExpecting && !nested) {
      const nextChr = this.str.charAt(i + 1);
      this.closeText(i);
      this.list.push(nextChr && ![" ", "	", "\r", "\n", ",", ";"].includes(nextChr) ? TOKEN_OPERATOR | TOKEN_NO_BREAK : TOKEN_OPERATOR, i, i + 1);
      if (chr !== ")") {
        this.afterAt = false;
      }
      this.operatorExpecting = "";
      this.escaped = false;
      this.resetInner();
      return;
    } else if (!this.operatorExpecting && !(this.inDomainLiteral && chr === ":") && chr in this.operators) {
      this.closeText(i);
      this.list.push(TOKEN_OPERATOR, i, i + 1);
      if (chr === ":") {
        this.inGroup = true;
      } else if (chr === ";") {
        this.inGroup = false;
      }
      if (chr !== "(") {
        this.afterAt = false;
      }
      this.operatorExpecting = this.operators[chr];
      this.escaped = false;
      this.resetInner();
      return;
    } else if ((this.operatorExpecting === '"' || this.operatorExpecting === ")") && chr === "\\") {
      this.escaped = true;
      if (this.node >= 0) {
        this.list.slots[this.node * 3] |= TOKEN_DIRTY;
      }
      return;
    }
    if (this.node < 0) {
      this.node = this.list.push((this.operatorExpecting === '"' || this.operatorExpecting === ")" ? TOKEN_ESCAPES : 0) | (this.escaped ? TOKEN_STARTS_ESCAPED : 0), i, i);
    }
    if (chr === "\n") {
      chr = " ";
      this.list.slots[this.node * 3] |= TOKEN_DIRTY;
    }
    if (chr.charCodeAt(0) >= 33 || chr === " " || chr === "	") {
      if (!this.operatorExpecting && chr !== " " && chr !== "	") {
        this.afterAt = chr === "@";
      }
    } else {
      this.list.slots[this.node * 3] |= chr === "\r" ? TOKEN_DIRTY : TOKEN_DIRTY | TOKEN_CONTROL;
    }
    this.escaped = false;
  }
  /**
   * Tracks the quoted strings, comments and domain literals inside an angle-addr, which its
   * closer must not be read from. A backslash escapes the next character inside a quoted
   * string and a comment. A domain literal opens right after an "@" and ends at the "]".
   * dtext holds the list separators as well, and inside the brackets they never split the
   * list anyway.
   *
   * @param chr Character from the address field
   * @return true while the character sits inside one of them, the one that closes it included
   */
  trackInner(chr) {
    if (this.innerEscaped) {
      this.innerEscaped = false;
      return true;
    }
    if (this.innerQuoted) {
      if (chr === "\\") {
        this.innerEscaped = true;
      } else if (chr === '"') {
        this.innerQuoted = false;
      }
      return true;
    }
    if (this.innerComment) {
      if (chr === "\\") {
        this.innerEscaped = true;
      } else if (chr === "(") {
        this.innerComment++;
      } else if (chr === ")") {
        this.innerComment--;
      }
      return true;
    }
    if (this.innerLiteral) {
      if (chr === "]") {
        this.innerLiteral = false;
      }
      return true;
    }
    if (chr === '"') {
      this.innerQuoted = true;
      return true;
    }
    if (chr === "(") {
      this.innerComment = 1;
      return true;
    }
    if (chr === "[" && this.afterAt) {
      this.innerLiteral = true;
      return true;
    }
    if (!isSpaceCode(chr.charCodeAt(0))) {
      this.afterAt = chr === "@";
    }
    return false;
  }
  /**
   * Forgets the nesting collected for the operator that just opened or ended
   */
  resetInner() {
    this.innerQuoted = false;
    this.innerComment = 0;
    this.innerLiteral = false;
    this.innerEscaped = false;
  }
};
function mergeNameFragments(list2) {
  const merged = [];
  for (let i = list2.length - 1; i >= 0; i--) {
    const current2 = list2[i];
    const next = merged.length ? merged[merged.length - 1] : null;
    if (next && current2.address === "" && current2.name && !current2.group && next.address && next.name) {
      next.name = current2.name + ", " + next.name;
    } else {
      merged.push(current2);
    }
  }
  return merged.reverse();
}
function parseAddressList(str) {
  const tokens = new Tokenizer(str).tokenize();
  const parsedAddresses = [];
  let group = null;
  let members = [];
  let from = 0;
  for (let i = 0, len = tokens.length; i <= len; i++) {
    const operator = i < len ? tokens.operatorAt(i) : "";
    if (i < len && operator !== "," && operator !== ";" && operator !== ":") {
      continue;
    }
    if (operator === ":") {
      if (!group) {
        group = { name: groupName(tokens, from, i), group: [] };
        members = [];
      }
      from = i + 1;
      continue;
    }
    if (i > from) {
      (group ? members : parsedAddresses).push(_handleAddress(tokens, from, i));
    }
    from = i + 1;
    if (group && (operator === ";" || i === len)) {
      group.group = mergeNameFragments(members);
      parsedAddresses.push(group);
      group = null;
    }
  }
  return mergeNameFragments(parsedAddresses);
}
function addressParser(str, options) {
  const parsedAddresses = parseAddressList(str);
  if (options && options.flatten) {
    let addresses = [];
    let walkAddressList = (list2) => {
      list2.forEach((address) => {
        if (address.group) {
          return walkAddressList(address.group);
        } else {
          addresses.push(address);
        }
      });
    };
    walkAddressList(parsedAddresses);
    return addresses;
  }
  return parsedAddresses;
}
var address_parser_default = addressParser;

// ../../../home/claude/wt-scale/backend/node_modules/postal-mime/dist/esm/base64-encoder.js
function base64ArrayBuffer(arrayBuffer) {
  let base64 = "";
  const encodings = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  const bytes = new Uint8Array(arrayBuffer);
  const byteLength = bytes.byteLength;
  const byteRemainder = byteLength % 3;
  const mainLength = byteLength - byteRemainder;
  let a, b, c, d;
  let chunk;
  for (let i = 0; i < mainLength; i = i + 3) {
    chunk = bytes[i] << 16 | bytes[i + 1] << 8 | bytes[i + 2];
    a = (chunk & 16515072) >> 18;
    b = (chunk & 258048) >> 12;
    c = (chunk & 4032) >> 6;
    d = chunk & 63;
    base64 += encodings[a] + encodings[b] + encodings[c] + encodings[d];
  }
  if (byteRemainder === 1) {
    chunk = bytes[mainLength];
    a = (chunk & 252) >> 2;
    b = (chunk & 3) << 4;
    base64 += encodings[a] + encodings[b] + "==";
  } else if (byteRemainder === 2) {
    chunk = bytes[mainLength] << 8 | bytes[mainLength + 1];
    a = (chunk & 64512) >> 10;
    b = (chunk & 1008) >> 4;
    c = (chunk & 15) << 2;
    base64 += encodings[a] + encodings[b] + encodings[c] + "=";
  }
  return base64;
}

// ../../../home/claude/wt-scale/backend/node_modules/postal-mime/dist/esm/otp-token.js
var MAX_FIELD_LENGTH = 8192;
var NUMBER = /-?(?:\d{1,12}\.\d{1,3}|\d{1,15})/y;
var STRING = /"((?:[\x20\x21\x23-\x5b\x5d-\x7e]|\\["\\])*)"/y;
var TOKEN = /[A-Za-z*][!#$%&'*+\-.^_`|~0-9A-Za-z:/]*/y;
var BYTE_SEQUENCE = /:[A-Za-z0-9+/=]*:/y;
var BOOLEAN = /\?[01]/y;
var DATE = /@-?\d{1,15}/y;
var DISPLAY_STRING = /%"((?:[\x20\x21\x23\x24\x26-\x7e]|%[0-9a-f]{2})*)"/y;
var KEY2 = /[a-z*][a-z0-9_\-.*]*/y;
var SPACES = / */y;
function match(cursor, re) {
  re.lastIndex = cursor.pos;
  const result = re.exec(cursor.input);
  if (result) {
    cursor.pos = re.lastIndex;
  }
  return result;
}
function parseString(cursor) {
  const result = match(cursor, STRING);
  return result && result[1].replace(/\\(["\\])/g, "$1");
}
function isDisplayString(cursor) {
  const result = match(cursor, DISPLAY_STRING);
  if (!result) {
    return false;
  }
  try {
    decodeURIComponent(result[1]);
    return true;
  } catch {
    return false;
  }
}
function parseBareItem(cursor) {
  const c = cursor.input.charAt(cursor.pos);
  switch (c) {
    case '"':
      return parseString(cursor) ?? false;
    case ":":
      return !!match(cursor, BYTE_SEQUENCE);
    case "?":
      return !!match(cursor, BOOLEAN);
    case "@":
      return !!match(cursor, DATE);
    case "%":
      return isDisplayString(cursor);
  }
  return !!match(cursor, c === "-" || c >= "0" && c <= "9" ? NUMBER : TOKEN);
}
function parseStringItem(value) {
  const cursor = { input: value, pos: 0 };
  match(cursor, SPACES);
  const item = parseString(cursor);
  if (item === null) {
    return null;
  }
  const params = /* @__PURE__ */ new Map();
  while (cursor.input[cursor.pos] === ";") {
    cursor.pos++;
    match(cursor, SPACES);
    const key = match(cursor, KEY2);
    if (!key) {
      return null;
    }
    let paramValue = true;
    if (cursor.input[cursor.pos] === "=") {
      cursor.pos++;
      paramValue = parseBareItem(cursor);
      if (paramValue === false) {
        return null;
      }
    }
    params.set(key[0], paramValue);
  }
  match(cursor, SPACES);
  return cursor.pos === cursor.input.length ? { value: item, params } : null;
}
function isOtpOrigin(origin) {
  let url;
  try {
    url = new URL(origin);
  } catch {
    return false;
  }
  if (url.origin !== origin || !/^([a-z0-9_-]+\.)*[a-z0-9_-]+$|^\[[0-9a-f:.]+\]$/.test(url.hostname)) {
    return false;
  }
  const isLoopback = /^(localhost|.+\.localhost|127(\.\d+){3}|\[::1\])$/.test(url.hostname);
  return url.protocol === "https:" || url.protocol === "http:" && isLoopback;
}
function getOtp(headers) {
  let otpHeader;
  for (const header of headers) {
    if (header.key === "otp-token") {
      if (otpHeader) {
        return void 0;
      }
      otpHeader = header;
    }
  }
  if (!otpHeader || otpHeader.value.length > MAX_FIELD_LENGTH) {
    return void 0;
  }
  const parsed = parseStringItem(otpHeader.value);
  const origin = parsed?.params.get("origin");
  if (!parsed?.value || typeof origin !== "string" || !isOtpOrigin(origin)) {
    return void 0;
  }
  return { code: parsed.value, origin };
}

// ../../../home/claude/wt-scale/backend/node_modules/postal-mime/dist/esm/postal-mime.js
function isReadableStream(value) {
  return !!value && typeof value.getReader === "function";
}
function isBlob(value) {
  return value instanceof Blob || Object.prototype.toString.call(value) === "[object Blob]";
}
function isArrayBuffer(value) {
  const tag = Object.prototype.toString.call(value);
  return tag === "[object ArrayBuffer]" || tag === "[object SharedArrayBuffer]";
}
var ATTACHMENT_ENCODINGS = /* @__PURE__ */ new Set(["arraybuffer", "base64", "utf8"]);
function parseAttachmentEncoding(value) {
  const encoding = String(value || "").replace(/[-_\s]/g, "").toLowerCase() || "arraybuffer";
  if (!ATTACHMENT_ENCODINGS.has(encoding)) {
    throw createError("EINVALIDOPTION", `Unknown attachment encoding ${encoding}`);
  }
  return encoding;
}
function renderEntry(textEntry, textType, convert) {
  if (textEntry.type === "subMessage") {
    return textType === "html" ? formatHtmlHeader(textEntry.value) : formatTextHeader(textEntry.value);
  }
  if (!convert) {
    return textEntry.value;
  }
  return textType === "html" ? textToHtml(textEntry.value) : htmlToText2(textEntry.value);
}
var LINE_FEED = new Uint8Array([10]);
var MAX_NESTING_DEPTH = 256;
var MAX_HEADERS_SIZE = 2 * 1024 * 1024;
var MAX_PART_COUNT = 1e4;
var MAX_RFC822_NESTING_DEPTH = 10;
var MAX_FORWARDED_ADDRESSES = 1e4;
function countAddresses(addresses) {
  if (!addresses) {
    return 0;
  }
  let count2 = 0;
  for (const address of Array.isArray(addresses) ? addresses : [addresses]) {
    count2 += 1 + (address.group ? address.group.length : 0);
  }
  return count2;
}
function parseLimitOption(value, defaultValue, name, min = 0) {
  if (value === void 0 || value === null) {
    return defaultValue;
  }
  if (typeof value !== "number" || !Number.isInteger(value) || value < min) {
    throw createError("EINVALIDOPTION", `${name} must be a ${min ? "positive" : "non-negative"} integer`);
  }
  return value;
}
function parseLimits(options) {
  return {
    maxNestingDepth: parseLimitOption(options.maxNestingDepth, MAX_NESTING_DEPTH, "maxNestingDepth"),
    maxHeadersSize: parseLimitOption(options.maxHeadersSize, MAX_HEADERS_SIZE, "maxHeadersSize"),
    // The root part is always counted, so a limit of zero can parse nothing, not even
    // an empty message, and it threw EMAXPARTCOUNT from the constructor, where only
    // EINVALIDOPTION is thrown
    maxPartCount: parseLimitOption(options.maxPartCount, MAX_PART_COUNT, "maxPartCount", 1),
    // A limit of 0 disables inline parsing entirely, so every message/rfc822 part
    // becomes an attachment.
    maxRfc822NestingDepth: parseLimitOption(options.maxRfc822NestingDepth, MAX_RFC822_NESTING_DEPTH, "maxRfc822NestingDepth"),
    maxForwardedAddresses: parseLimitOption(options.maxForwardedAddresses, MAX_FORWARDED_ADDRESSES, "maxForwardedAddresses")
  };
}
var PostalMime = class _PostalMime {
  /**
   * Parses a raw email message
   *
   * @param buf Raw email message
   * @param options Parser options
   * @returns The parsed email
   */
  // async so that an invalid option rejects the returned promise instead of throwing
  // synchronously, which would escape a `.catch()` chain
  static async parse(buf, options) {
    const parser = new _PostalMime(options);
    return parser.parse(buf);
  }
  constructor(options, parent) {
    this.options = options || {};
    this.rfc822NestingDepth = parent ? parent.rfc822NestingDepth + 1 : 0;
    this.limits = parent ? parent.limits : parseLimits(this.options);
    this.counters = parent ? parent.counters : { headerSize: 0, partCount: 0, forwardedAddresses: 0 };
    this.root = this.currentNode = new MimeNode({ postalMime: this });
    this.boundaries = new BoundaryStack();
    this.textContent = {};
    this.textMap = /* @__PURE__ */ new Map();
    this.textTypes = /* @__PURE__ */ new Set();
    this.attachments = [];
    this.forceRfc822Attachments = false;
    this.attachmentEncoding = parseAttachmentEncoding(this.options.attachmentEncoding);
    this.started = false;
  }
  /** @internal */
  async finalize() {
    await this.root.finalize();
  }
  /** @internal */
  async processLine(line, lineBreak, isFinal) {
    const match2 = this.boundaries.match(line);
    if (match2) {
      if (match2.isTerminator) {
        await match2.node.finalize(true);
        this.currentNode = match2.node.parentNode || this.root;
      } else {
        await match2.node.finalizeChildNodes(true);
        this.currentNode = new MimeNode({
          postalMime: this,
          parentNode: match2.node,
          parentMultipartType: match2.node.contentType.multipart
        });
      }
      if (isFinal) {
        return this.finalize();
      }
      return;
    }
    if (this.currentNode.feed(line, lineBreak)) {
      return this.processLine(line, lineBreak, isFinal);
    }
    if (isFinal) {
      return this.finalize();
    }
  }
  // Reads the next line without its line break. The break itself, the exact bytes between
  // the line and the next one, is returned alongside, because the body decoders write it
  // back out: a part has to keep the line endings it was sent with, see PassThroughDecoder.
  /** @internal */
  readLine() {
    let startPos = this.readPos;
    let endPos = this.readPos;
    while (this.readPos < this.av.length) {
      const c = this.av[this.readPos++];
      if (c !== 13 && c !== 10) {
        endPos = this.readPos;
      }
      if (c === 10) {
        return {
          bytes: new Uint8Array(this.buf, startPos, endPos - startPos),
          lineBreak: this.av.subarray(endPos, this.readPos),
          done: this.readPos >= this.av.length
        };
      }
    }
    return {
      bytes: new Uint8Array(this.buf, startPos, endPos - startPos),
      lineBreak: LINE_FEED,
      done: this.readPos >= this.av.length
    };
  }
  // Records a text part or a nested message under the node that selects it
  /** @internal */
  addTextEntry(selector, textType, item) {
    let textEntry = this.textMap.get(selector);
    if (!textEntry) {
      textEntry = {};
      this.textMap.set(selector, textEntry);
    }
    const entries = textEntry[textType] || [];
    textEntry[textType] = entries;
    entries.push(item);
    this.textTypes.add(textType);
  }
  // Sorts every leaf of the tree into text content, nested messages and attachments.
  // `alternative` is the closest enclosing multipart/alternative, if any: its text parts
  // are collected under the alternative itself, so that the body is assembled from one
  // representation of it rather than from every one. `related` tells whether the part
  // sits inside a multipart/related, where a Content-ID makes it an inline resource
  /** @internal */
  async collectNode(node, alternative, related) {
    if (!node.contentType.multipart) {
      const inlineRfc822 = this.isInlineMessageRfc822(node);
      const rfc822DepthExceeded = inlineRfc822 && this.rfc822NestingDepth >= this.limits.maxRfc822NestingDepth;
      if (inlineRfc822 && !rfc822DepthExceeded) {
        await this.collectSubMessage(node);
      } else if (this.isInlineTextNode(node)) {
        const textType = node.contentType.parsed.value === "text/html" ? "html" : "plain";
        this.addTextEntry(alternative || node, textType, { type: "text", value: node.getTextContent() });
      } else if (node.content) {
        this.collectAttachment(node, node.content, related, rfc822DepthExceeded);
      }
    } else if (node.contentType.multipart === "alternative") {
      alternative = node;
    } else if (node.contentType.multipart === "related") {
      related = true;
    }
    for (let childNode of node.childNodes) {
      await this.collectNode(childNode, alternative, related);
    }
  }
  // Parses an inline message/rfc822 part with a nested parser and takes over its text
  // parts and attachments
  /** @internal */
  async collectSubMessage(node) {
    const subParser = new _PostalMime({
      // Options that decide how a part is classified stay with the parser that
      // was configured, the limits and their counters come from this parser.
      // Attachments are encoded by the parent parser, so raw buffers are kept here.
      attachmentEncoding: "arraybuffer"
    }, this);
    const subMessage = await subParser.parse(node.content || new ArrayBuffer(0));
    this.counters.forwardedAddresses += countAddresses(subMessage.from) + countAddresses(subMessage.to) + countAddresses(subMessage.cc) + countAddresses(subMessage.bcc);
    if (this.counters.forwardedAddresses > this.limits.maxForwardedAddresses) {
      throw createError("EMAXFORWARDEDADDRESSES", `Maximum forwarded address count of ${this.limits.maxForwardedAddresses} addresses exceeded`);
    }
    const hasPlain = subParser.textTypes.has("plain");
    const hasHtml = subParser.textTypes.has("html");
    if (hasPlain || !hasHtml) {
      this.addTextEntry(node, "plain", { type: "subMessage", value: subMessage });
    }
    if (hasHtml) {
      this.addTextEntry(node, "html", { type: "subMessage", value: subMessage });
    }
    subParser.textMap.forEach((subTextEntry, subTextNode) => {
      this.textMap.set(subTextNode, subTextEntry);
    });
    for (let attachment of subMessage.attachments) {
      this.attachments.push(attachment);
    }
  }
  /** @internal */
  collectAttachment(node, content, related, rfc822DepthExceeded) {
    const filename = node.contentDisposition.parsed.params.filename || node.contentType.parsed.params.name || null;
    const attachment = {
      // An RFC 2231 filename is percent decoded without folding, since the same decoder
      // produces the boundary, so the fold happens here, see foldLineBreaks
      filename: filename ? decodeWords(foldLineBreaks(filename)) : null,
      mimeType: node.contentType.parsed.value,
      disposition: node.contentDisposition.parsed.value || null
    };
    if (related && node.contentId && !rfc822DepthExceeded) {
      attachment.related = true;
    }
    if (rfc822DepthExceeded) {
      attachment.rfc822DepthExceeded = true;
    }
    if (node.contentDescription) {
      attachment.description = decodeWords(node.contentDescription);
    }
    if (node.contentId) {
      attachment.contentId = node.contentId;
    }
    switch (node.contentType.parsed.value) {
      // Special handling for calendar events
      case "text/calendar":
      case "application/ics": {
        if (node.contentType.parsed.params.method) {
          attachment.method = node.contentType.parsed.params.method.toString().toUpperCase().trim();
        }
        const decodedText = node.getTextContent();
        let end = decodedText.length;
        while (end > 0 && decodedText.charCodeAt(end - 1) === 10) {
          end--;
        }
        attachment.content = textEncoder.encode(decodedText.slice(0, end) + "\n");
        break;
      }
      // Regular attachments
      default:
        attachment.content = content;
    }
    this.attachments.push(attachment);
  }
  // Joins the collected text parts into the plain and html bodies
  /** @internal */
  renderTextContent() {
    const textContent = {};
    this.textMap.forEach((mapEntry) => {
      this.textTypes.forEach((textType) => {
        const output = textContent[textType] || [];
        textContent[textType] = output;
        const ownEntries = mapEntry[textType];
        const entries = ownEntries || mapEntry[textType === "html" ? "plain" : "html"] || [];
        for (const textEntry of entries) {
          output.push(renderEntry(textEntry, textType, !ownEntries));
        }
      });
    });
    Object.keys(textContent).forEach((textType) => {
      this.textContent[textType] = textContent[textType].join("\n");
    });
  }
  /** @internal */
  isInlineTextNode(node) {
    if (node.contentDisposition.parsed.value === "attachment") {
      return false;
    }
    switch (node.contentType.parsed.value) {
      case "text/html":
      case "text/plain":
        return true;
      case "text/calendar":
      case "text/csv":
      default:
        return false;
    }
  }
  /** @internal */
  isInlineMessageRfc822(node) {
    if (this.forceRfc822Attachments || node.contentType.parsed.value !== "message/rfc822") {
      return false;
    }
    const encoding = node.contentTransferEncoding.encoding;
    if (encoding === "base64" || encoding === "quoted-printable") {
      return false;
    }
    let disposition = node.contentDisposition.parsed.value || (this.options.rfc822Attachments ? "attachment" : "inline");
    return disposition === "inline";
  }
  // A delivery status or feedback report carries the offending message as a part. It is
  // evidence rather than content, so it is not inlined into the body of the report
  /** @internal */
  hasReportParts() {
    let found = false;
    let walk = (node) => {
      if (!node.contentType.multipart) {
        if (["message/delivery-status", "message/feedback-report"].includes(node.contentType.parsed.value)) {
          found = true;
        }
      }
      for (let childNode of node.childNodes) {
        walk(childNode);
      }
    };
    walk(this.root);
    return found;
  }
  /** @internal */
  async resolveStream(stream) {
    let chunkLen = 0;
    let chunks = [];
    const reader = stream.getReader();
    while (true) {
      const { done, value } = await reader.read();
      if (done) {
        break;
      }
      if (!ArrayBuffer.isView(value)) {
        const error = createError("EINVALIDINPUT", "Stream chunks must be Uint8Array values");
        reader.cancel(error).catch(() => {
        });
        throw error;
      }
      chunks.push(new Uint8Array(value.buffer, value.byteOffset, value.byteLength));
      chunkLen += value.byteLength;
    }
    const result = new Uint8Array(chunkLen);
    let chunkPointer = 0;
    for (let chunk of chunks) {
      result.set(chunk, chunkPointer);
      chunkPointer += chunk.length;
    }
    return result;
  }
  /** @internal */
  async resolveInput(buf) {
    let input = buf;
    if (isReadableStream(input)) {
      input = await this.resolveStream(input);
    }
    input = input || new ArrayBuffer(0);
    if (typeof input === "string") {
      input = textEncoder.encode(input);
    }
    if (isBlob(input)) {
      input = await blobToArrayBuffer(input);
    }
    if (ArrayBuffer.isView(input)) {
      return input.buffer.slice(input.byteOffset, input.byteOffset + input.byteLength);
    }
    if (!isArrayBuffer(input)) {
      throw createError("EINVALIDINPUT", "Unsupported email input type");
    }
    return input;
  }
  // Properties are added in the order the output has always had them, so the required
  // ones are filled in below rather than in the literal
  /** @internal */
  buildMessage() {
    const headers = this.root.headers;
    const message = {
      headers: headers.map((entry) => ({
        key: entry.key,
        originalKey: entry.originalKey,
        value: entry.value
      }))
    };
    for (const key of ["from", "sender"]) {
      const addressHeader = headers.find((line) => line.key === key);
      if (addressHeader && addressHeader.value) {
        const addresses = address_parser_default(addressHeader.value);
        if (addresses && addresses.length) {
          message[key] = addresses[0];
        }
      }
    }
    for (const [key, camelKey] of [
      ["delivered-to", "deliveredTo"],
      ["return-path", "returnPath"]
    ]) {
      const addressHeader = headers.find((line) => line.key === key);
      if (addressHeader && addressHeader.value) {
        const addresses = address_parser_default(addressHeader.value);
        if (addresses && addresses.length && addresses[0].address) {
          message[camelKey] = addresses[0].address;
        }
      }
    }
    for (const [key, camelKey] of [
      ["to", "to"],
      ["cc", "cc"],
      ["bcc", "bcc"],
      ["reply-to", "replyTo"]
    ]) {
      const addresses = [];
      for (const entry of headers) {
        if (entry.key === key && entry.value) {
          for (const address of address_parser_default(entry.value)) {
            addresses.push(address);
          }
        }
      }
      if (addresses.length) {
        message[camelKey] = addresses;
      }
    }
    for (const [key, camelKey] of [
      ["subject", "subject"],
      ["message-id", "messageId"],
      ["in-reply-to", "inReplyTo"],
      ["references", "references"]
    ]) {
      const header = headers.find((line) => line.key === key);
      if (header && header.value) {
        message[camelKey] = decodeWords(header.value);
      }
    }
    let dateHeader = headers.find((line) => line.key === "date");
    if (dateHeader) {
      let date = new Date(dateHeader.value);
      message.date = date.toString() === "Invalid Date" ? dateHeader.value : date.toISOString();
    }
    const otp = getOtp(headers);
    if (otp) {
      message.otp = otp;
    }
    if (this.textContent.html) {
      message.html = this.textContent.html;
    }
    if (this.textContent.plain) {
      message.text = this.textContent.plain;
    }
    message.attachments = this.attachments;
    message.headerLines = this.root.rawHeaderLines.slice();
    return message;
  }
  // Every attachment holds binary content at this point, since nested parsers are
  // created with the arraybuffer encoding. The string check narrows the public content
  // type rather than handling a reachable case
  /** @internal */
  encodeAttachments() {
    switch (this.attachmentEncoding) {
      case "arraybuffer":
        break;
      case "base64":
        for (let attachment of this.attachments) {
          if (attachment.content && typeof attachment.content !== "string") {
            attachment.content = base64ArrayBuffer(attachment.content);
            attachment.encoding = "base64";
          }
        }
        break;
      case "utf8": {
        let attachmentDecoder = new TextDecoder("utf8");
        for (let attachment of this.attachments) {
          if (attachment.content && typeof attachment.content !== "string") {
            attachment.content = attachmentDecoder.decode(attachment.content);
            attachment.encoding = "utf8";
          }
        }
        break;
      }
    }
  }
  /**
   * Parses a raw email message. A parser instance can be used once
   *
   * @param buf Raw email message
   * @returns The parsed email
   */
  async parse(buf) {
    if (this.started) {
      throw createError("EPARSERREUSED", "Can not reuse parser, create a new PostalMime object");
    }
    this.started = true;
    this.buf = await this.resolveInput(buf);
    this.av = new Uint8Array(this.buf);
    this.readPos = 0;
    while (this.readPos < this.av.length) {
      const line = this.readLine();
      await this.processLine(line.bytes, line.lineBreak, line.done);
    }
    this.forceRfc822Attachments = Boolean(this.options.forceRfc822Attachments) || this.hasReportParts();
    await this.collectNode(this.root, false, false);
    if (this.rfc822NestingDepth === 0) {
      this.renderTextContent();
    }
    const message = this.buildMessage();
    this.encodeAttachments();
    return message;
  }
};

// src/email.ts
var MAX_MAIL_BYTES = 2e6;
var MAX_TEXT = 3e5;
var MAX_INBOX_ITEMS = 20;
function codeFromAddress(to, local, domain) {
  const m = /^([^@\s]+)@([^@\s]+)$/.exec(to.trim().toLowerCase());
  if (!m || m[2] !== domain.toLowerCase()) return null;
  const [base, code] = m[1].split("+", 2);
  if (base !== local.toLowerCase() || !code || !/^[a-z2-7]{12}$/.test(code)) return null;
  return code;
}
function senderAllowed(from, list2) {
  if (!list2?.trim()) return true;
  const sender = from.trim().toLowerCase();
  return list2.split(",").map((s) => s.trim().toLowerCase()).filter(Boolean).includes(sender);
}
async function readRaw(stream, limit) {
  const reader = stream.getReader();
  const chunks = [];
  let total = 0;
  for (; ; ) {
    const { done, value } = await reader.read();
    if (done) break;
    total += value.byteLength;
    if (total > limit) {
      await reader.cancel();
      return null;
    }
    chunks.push(value);
  }
  const out = new Uint8Array(total);
  let off = 0;
  for (const c of chunks) {
    out.set(c, off);
    off += c.byteLength;
  }
  return out;
}
async function messageText(raw) {
  const mail = await PostalMime.parse(raw);
  const parts = [];
  const body = (m) => m.text?.trim() ? m.text : m.html ? htmlToText(m.html) : "";
  parts.push(body(mail));
  for (const a of mail.attachments ?? []) {
    if (a.mimeType === "message/rfc822" && a.content) {
      const inner = await PostalMime.parse(a.content);
      parts.push(body(inner));
    }
  }
  if (mail.subject) parts.unshift(mail.subject);
  return parts.join("\n").slice(0, MAX_TEXT);
}
async function candidatesFromMail(raw, now, order) {
  return parseText(await messageText(raw), { now, dateOrder: order, limit: 12 });
}
async function handleEmail(message, env) {
  const domain = env.EMAIL_DOMAIN?.trim();
  if (!domain) return message.setReject("Email import is not set up");
  const code = codeFromAddress(message.to, env.EMAIL_LOCAL?.trim() || "trips", domain);
  if (!code) return message.setReject("Unknown address");
  if (!senderAllowed(message.from, env.ALLOWED_SENDERS)) return message.setReject("Sender not allowed");
  if (message.rawSize > MAX_MAIL_BYTES) return message.setReject("Message too large");
  const now = Math.floor(Date.now() / 1e3);
  if (!await allow(env.DB, `mail:${code}`, limits(env).mailPerDay, 86400, now)) return message.setReject("Too many messages today");
  const inbox = await env.DB.prepare("SELECT id, public_key FROM inboxes WHERE code = ?1").bind(code).first();
  if (!inbox) return message.setReject("Unknown address");
  const raw = await readRaw(message.raw, MAX_MAIL_BYTES);
  if (!raw) return message.setReject("Message too large");
  const order = env.DATE_ORDER?.toUpperCase() === "MDY" ? "MDY" : "DMY";
  let candidates2 = [];
  try {
    candidates2 = await candidatesFromMail(raw, /* @__PURE__ */ new Date(), order);
  } catch {
    candidates2 = [];
  }
  await storeCandidates(env, inbox.id, inbox.public_key, candidates2, Date.now());
}
async function storeCandidates(env, id, publicKey, candidates2, receivedAt) {
  const pub = fromBase64(publicKey);
  if (!pub) throw new Error("bad key");
  const plain = new TextEncoder().encode(JSON.stringify({ v: 1, receivedAt, candidates: candidates2 }));
  const box = await sealToDevice(pub, plain);
  const itemId = crypto.randomUUID();
  await env.DB.batch([
    env.DB.prepare("INSERT INTO inbox_items (item_id, id, received_at, box) VALUES (?1, ?2, ?3, ?4)").bind(itemId, id, receivedAt, JSON.stringify(box)),
    env.DB.prepare(
      "DELETE FROM inbox_items WHERE id = ?1 AND item_id NOT IN (SELECT item_id FROM inbox_items WHERE id = ?1 ORDER BY received_at DESC LIMIT ?2)"
    ).bind(id, MAX_INBOX_ITEMS)
  ]);
  return itemId;
}

// src/poller.ts
var MAX_POLLS_PER_RUN = 8;
var MAX_STATUS_BYTES = 96e3;
var CLAIM_SECONDS = 10 * 60;
var HOST = "aerodatabox.p.rapidapi.com";
var RATE_CLEANUP_ROWS = 5e3;
async function cleanup(env, now, hourly = true) {
  const nowMs = now * 1e3;
  const statements = [
    env.DB.prepare("DELETE FROM watches WHERE arr < ?1").bind(now - 6 * 3600),
    env.DB.prepare("DELETE FROM statuses WHERE arr < ?1 OR fkey NOT IN (SELECT fkey FROM watches)").bind(now - 6 * 3600),
    // Live pages past landing + 6 hours.
    env.DB.prepare("DELETE FROM shares WHERE expires_at <= ?1").bind(now)
  ];
  if (hourly) {
    statements.push(
      env.DB.prepare("DELETE FROM inbox_items WHERE received_at < ?1").bind(nowMs - 30 * 864e5),
      // Sync documents nobody has touched for over a year.
      env.DB.prepare("DELETE FROM sync_docs WHERE updated_at < ?1").bind(nowMs - 400 * 864e5),
      env.DB.prepare("DELETE FROM rate WHERE rowid IN (SELECT rowid FROM rate WHERE win < ?1 LIMIT ?2)").bind(now - 2 * 86400, RATE_CLEANUP_ROWS),
      env.DB.prepare("DELETE FROM budgets WHERE day < ?1").bind(utcDay(now - 3 * 86400))
    );
  }
  await env.DB.batch(statements);
  if (hourly) {
    await cleanupIdempotency(env, now);
    await cleanupEarly(env, now);
  }
}
async function cleanupIdempotency(env, now) {
  try {
    await env.DB.prepare(
      "DELETE FROM idempotency WHERE (account_id, idem_key) IN (SELECT account_id, idem_key FROM idempotency WHERE created_at < ?1 LIMIT ?2)"
    ).bind(now - IDEMPOTENCY_TTL, RATE_CLEANUP_ROWS).run();
    return true;
  } catch (e) {
    console.warn("idempotency clean-up skipped:", e instanceof Error ? e.message : String(e));
    return false;
  }
}
async function spend(env, owner, now, budget) {
  const row = await env.DB.prepare(
    "INSERT INTO budgets (owner, day, used) VALUES (?1, ?2, 1) ON CONFLICT (owner, day) DO UPDATE SET used = used + 1 RETURNING used"
  ).bind(owner, utcDay(now)).first();
  return (row?.used ?? 1) <= budget;
}
async function pollDue(env, now, fetcher = fetch) {
  const report2 = { checked: 0, changed: 0, skipped: 0, bytes: 0 };
  if (!env.AERODATABOX_KEY && !env.KEY_WRAP_SECRET) return report2;
  const near = Number(env.NEAR_POLL_MINUTES ?? "15") || 15;
  const budget = Number(env.DAILY_POLL_BUDGET ?? "25") || 25;
  const picked = await env.DB.prepare(
    `UPDATE statuses SET next_poll = ?3
     WHERE fkey IN (SELECT fkey FROM statuses WHERE next_poll <= ?1 ORDER BY next_poll LIMIT ?2)
     RETURNING fkey, dep, arr, signature`
  ).bind(now, MAX_POLLS_PER_RUN, now + CLAIM_SECONDS).all();
  if (!picked.results.length) return report2;
  const owners = /* @__PURE__ */ new Map();
  if (!env.AERODATABOX_KEY) {
    const rows = await env.DB.prepare(
      `SELECT w.fkey AS fkey, MIN(w.id) AS owner FROM watches w JOIN provider_keys k ON k.id = w.id
       WHERE w.fkey IN (SELECT value FROM json_each(?1)) GROUP BY w.fkey`
    ).bind(JSON.stringify(picked.results.map((r) => r.fkey))).all();
    for (const r of rows.results) owners.set(r.fkey, r.owner);
  }
  const due = picked.results.map((r) => ({ ...r, owner: owners.get(r.fkey) ?? null })).sort((a, b) => a.dep - b.dep || (a.fkey < b.fkey ? -1 : 1));
  const keys = /* @__PURE__ */ new Map();
  for (const row of due) {
    const next = nextPoll(row.dep, row.arr, now, { nearMinutes: near });
    if (next === null) {
      await env.DB.prepare("DELETE FROM statuses WHERE fkey = ?1").bind(row.fkey).run();
      continue;
    }
    let apiKey = env.AERODATABOX_KEY ?? null;
    let owner = "env";
    if (!apiKey && row.owner && env.KEY_WRAP_SECRET) {
      owner = row.owner;
      if (!keys.has(owner)) {
        const w = await env.DB.prepare("SELECT wrapped FROM provider_keys WHERE id = ?1").bind(owner).first();
        keys.set(owner, w ? await unwrapSecret(env.KEY_WRAP_SECRET, w.wrapped, owner) : null);
      }
      apiKey = keys.get(owner) ?? null;
    }
    if (!apiKey || !await spend(env, owner, now, budget)) {
      report2.skipped++;
      await env.DB.prepare("UPDATE statuses SET next_poll = ?2 WHERE fkey = ?1").bind(row.fkey, now + 3600).run();
      continue;
    }
    const url = `https://${HOST}${lookupPath(row.fkey)}?withAircraftImage=false&withLocation=true&dateLocalRole=Departure`;
    let nextAt = next;
    try {
      const res = await fetcher(url, { headers: { "X-RapidAPI-Key": apiKey, "X-RapidAPI-Host": HOST } });
      report2.checked++;
      if (res.status === 429) {
        nextAt = now + 1800;
      } else if (res.ok && res.status !== 204) {
        const text = await res.text();
        if (text.length <= MAX_STATUS_BYTES) {
          report2.bytes += text.length;
          const parsed = JSON.parse(text);
          const sig = statusSignature(parsed);
          const changed = sig !== row.signature;
          if (changed) report2.changed++;
          const nowMs = now * 1e3;
          await env.DB.prepare(
            "UPDATE statuses SET data = ?2, signature = ?3, fetched_at = ?4, changed_at = CASE WHEN ?5 THEN ?4 ELSE changed_at END, next_poll = ?6 WHERE fkey = ?1"
          ).bind(row.fkey, text, sig, nowMs, changed ? 1 : 0, nextAt).run();
          continue;
        }
      }
    } catch {
    }
    await env.DB.prepare("UPDATE statuses SET next_poll = ?2 WHERE fkey = ?1").bind(row.fkey, nextAt).run();
  }
  return report2;
}

// src/cron.ts
var POLL_BYTES_BEFORE_TRENDING = 15e4;
function cronSlot(now) {
  return Math.floor((now % 3600 + 3600) % 3600 / 600);
}
async function runScheduled(env, now) {
  const slot = cronSlot(now);
  const poll = await pollDue(env, now);
  const hourly = slot === 0;
  await cleanup(env, now, hourly);
  const run = { slot, poll, hourly, trending: false, cleanups: false };
  if (!env.FEED_SECRET) return run;
  run.trending = await refreshTrendingIfDue(env, now, { slot, busy: poll.bytes > POLL_BYTES_BEFORE_TRENDING });
  if (!run.trending && !TRENDING_SLOTS.includes(slot)) {
    await cleanupSocial(env, now);
    await cleanupActivity(env, now);
    run.cleanups = true;
  }
  return run;
}

// src/index.ts
var index_default = {
  fetch(req, env, ctx) {
    return handleFetch(req, env, ctx);
  },
  async scheduled(_controller, env) {
    await runScheduled(env, Math.floor(Date.now() / 1e3));
  },
  email(message, env) {
    return handleEmail(message, env);
  }
};
export {
  index_default as default
};
