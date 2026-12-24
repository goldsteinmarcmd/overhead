/**
 * What each satellite is, who runs it and which kind of orbit it has.
 * Shared by build.js and by the update script inside the iOS app.
 */

// ---------------------------------------------------------------- categories

const CATEGORIES = [
  { id: 'station',    label: 'Crewed stations',      color: '#ffffff' },
  { id: 'navigation', label: 'Navigation',           color: '#ffd166' },
  { id: 'comms-leo',  label: 'Comms — LEO broadband', color: '#4cc9f0' },
  { id: 'comms-geo',  label: 'Comms — GEO',          color: '#b388ff' },
  { id: 'earth',      label: 'Earth observation',    color: '#06d6a0' },
  { id: 'weather',    label: 'Weather',              color: '#5ee7df' },
  { id: 'science',    label: 'Science',              color: '#ff9f1c' },
  { id: 'military',   label: 'Military / intel',     color: '#ef476f' },
  { id: 'tech',       label: 'Tech demo / smallsat', color: '#8d99ae' },
  { id: 'derelict',   label: 'Derelict',             color: '#6c757d' },
];

const OWNERS = [
  { id: 'us',      label: 'United States',  flag: '🇺🇸' },
  { id: 'cn',      label: 'China',          flag: '🇨🇳' },
  { id: 'ru',      label: 'Russia',         flag: '🇷🇺' },
  { id: 'eu',      label: 'Europe',         flag: '🇪🇺' },
  { id: 'uk',      label: 'United Kingdom', flag: '🇬🇧' },
  { id: 'jp',      label: 'Japan',          flag: '🇯🇵' },
  { id: 'in',      label: 'India',          flag: '🇮🇳' },
  { id: 'intl',    label: 'Multinational',  flag: '🌐' },
  { id: 'other',   label: 'Other / unknown',flag: '🛰' },
];

/**
 * Ordered rules. First match wins, so put the specific constellations that
 * dominate the catalog (Starlink, OneWeb) at the top — it saves ~16k regex
 * walks and they are unambiguous anyway.
 */
const RULES = [
  [/^STARLINK/,                            'comms-leo',  'us',   'SpaceX'],
  [/^ONEWEB/,                              'comms-leo',  'uk',   'Eutelsat OneWeb'],
  [/^(QIANFAN|SPACESAIL|G[6-9]0|CHUTIAN)/, 'comms-leo',  'cn',   'Spacesail / Qianfan'],
  [/^(HULIANWANG|GUOWANG|SATNET)/,         'comms-leo',  'cn',   'China SatNet'],
  [/^(KUIPER|AMAZON LEO)/,                 'comms-leo',  'us',   'Amazon Leo (formerly Kuiper)'],
  [/^IRIDIUM/,                             'comms-leo',  'us',   'Iridium Communications'],
  [/^GLOBALSTAR/,                          'comms-leo',  'us',   'Globalstar'],
  [/^ORBCOMM/,                             'comms-leo',  'us',   'ORBCOMM'],
  [/^(SWARM|SPACEBEE)/,                    'comms-leo',  'us',   'Swarm / SpaceX'],
  [/^(LEMUR|SPIRE)/,                       'earth',      'us',   'Spire Global'],
  [/^(FLOCK|SKYSAT|PELICAN|TANAGER|EDDA)/, 'earth',      'us',   'Planet Labs PBC'],

  // Crewed stations
  [/^(ISS|CSS|TIANGONG|ZARYA|NAUKA|PROGRESS|SOYUZ-MS|CREW DRAGON|TIANZHOU|SHENZHOU|CYGNUS|DRAGON)/,
                                           'station',    'intl', 'Human spaceflight'],

  // Navigation
  [/^(GPS|NAVSTAR)/,                       'navigation', 'us',   'US Space Force'],
  [/^GSAT0/,                               'navigation', 'eu',   'EUSPA / Galileo'],
  [/^BEIDOU/,                              'navigation', 'cn',   'China Satellite Navigation Office'],
  [/^(QZS|MICHIBIKI)/,                     'navigation', 'jp',   'Cabinet Office of Japan'],
  [/^(IRNSS|NVS-)/,                        'navigation', 'in',   'ISRO / NavIC'],

  // Weather
  [/^(GOES|NOAA|SUOMI|JPSS|DMSP|POES)/,    'weather',    'us',   'NOAA'],
  [/^(METOP|METEOSAT|MSG-)/,               'weather',    'eu',   'EUMETSAT'],
  [/^HIMAWARI/,                            'weather',    'jp',   'Japan Meteorological Agency'],
  [/^(FENGYUN|FY-)/,                       'weather',    'cn',   'China Meteorological Administration'],
  [/^(ELEKTRO|METEOR-M|METEOR M)/,         'weather',    'ru',   'Roshydromet'],
  [/^INSAT/,                               'weather',    'in',   'ISRO'],
  [/^(ARKTIKA)/,                           'weather',    'ru',   'Roscosmos'],

  // Earth observation
  [/^(LANDSAT|TERRA$|AQUA$|AURA$|ICESAT|SMAP|OCO |GPM|SWOT|GRACE|PACE|NISAR|CALIPSO|CLOUDSAT|SORCE|TEMPO)/,
                                           'earth',      'us',   'NASA / USGS'],
  [/^SENTINEL/,                            'earth',      'eu',   'ESA / Copernicus'],
  [/^(SPOT|PLEIADES|CSO-|HELIOS)/,         'earth',      'eu',   'CNES / Airbus'],
  [/^(TERRASAR|TANDEM|ENMAP|EROS|RAPIDEYE)/,'earth',     'eu',   'DLR / Airbus'],
  [/^(COSMO-SKYMED|PRISMA)/,               'earth',      'eu',   'Italian Space Agency'],
  [/^(WORLDVIEW|GEOEYE|IKONOS|LEGION)/,    'earth',      'us',   'Maxar Technologies'],
  [/^(CAPELLA|BLACKSKY|HAWKEYE|UMBRA|ICEYE|SATELLOGIC|NUSAT)/,
                                           'earth',      'other','Commercial imaging'],
  [/^(GAOFEN|ZIYUAN|HAIYANG|JILIN|TIANHUI|SUPERVIEW|BEIJING-)/,
                                           'earth',      'cn',   'CNSA / commercial'],
  [/^(RESURS|KANOPUS|OBZOR)/,              'earth',      'ru',   'Roscosmos'],
  [/^(CARTOSAT|RESOURCESAT|RISAT|OCEANSAT|EOS-)/, 'earth','in',  'ISRO'],
  [/^(KOMPSAT|ARIRANG)/,                   'earth',      'other','KARI (South Korea)'],
  [/^(ALOS|GOSAT|IGS |ASNARO)/,            'earth',      'jp',   'JAXA'],
  [/^(RADARSAT|SCISAT)/,                   'earth',      'other','Canadian Space Agency'],
  [/^(JASON|SARAL|CRYOSAT|SWARM-|PROBA|AEOLUS|BIOMASS|EARTHCARE|SMOS|GOCE)/,
                                           'earth',      'eu',   'ESA'],
  [/^(PAZ|INGENIO|SEOSAT)/,                'earth',      'eu',   'Spain / Hisdesat'],

  // Science
  [/^(HST|CXO|FGRST|SWIFT|NUSTAR|IXPE|TESS|WISE|NEOWISE|SPITZER|KEPLER|JUNO|MAVEN|LUCY|PSYCHE|IMAP|PUNCH|SPHEREX)/,
                                           'science',    'us',   'NASA'],
  [/^(XMM|INTEGRAL|CHEOPS|GAIA|EUCLID|SOLAR ORBITER|BEPI|JUICE|PLATO|ARIEL)/,
                                           'science',    'eu',   'ESA'],
  [/^(SPEKTR|SPECTR)/,                     'science',    'ru',   'Roscosmos / IKI'],
  [/^(ASTROSAT|ADITYA)/,                   'science',    'in',   'ISRO'],
  [/^(EINSTEIN PROBE|SVOM|DAMPE|HXMT|XPOSAT|MOZI|QUESS)/,
                                           'science',    'cn',   'CAS / CNSA'],
  [/^(HINODE|AKATSUKI|XRISM|HITOMI|SOLAR-)/,'science',   'jp',   'JAXA'],

  // Military / intel
  [/^(USA |NROL|SBIRS|AEHF|WGS |MUOS|GSSAP|MILSTAR|DSCS|ORS-|STPSAT|TACRL|SDA-|TRANCHE)/,
                                           'military',   'us',   'US Department of Defense'],
  [/^(COSMOS|KOSMOS|BARS-M|BLAGOVEST|TUNDRA|RAZDAN)/,
                                           'military',   'ru',   'Russian Aerospace Forces'],
  [/^(YAOGAN|SHIJIAN|SHIYAN|TJS-|LUDI TANCE|CHUANGXIN)/,
                                           'military',   'cn',   'PLA / CASC'],
  [/^(SKYNET|NATO |SICRAL|SYRACUSE|ATHENA-FIDUS|COMSATBW|MILSATCOM)/,
                                           'military',   'eu',   'European MoD'],
  [/^(OFEK|TECSAR|EROS-)/,                 'military',   'other','Israel MoD'],
  [/^(KOMPSAT-5|425 PROJECT|ANASIS)/,      'military',   'other','South Korea'],

  // GEO communications
  [/^(INTELSAT|GALAXY|IS-)/,               'comms-geo',  'us',   'Intelsat / SES'],
  [/^(SES-|ASTRA|O3B|NSS-|AMC-)/,          'comms-geo',  'eu',   'SES S.A.'],
  [/^(EUTELSAT|HOTBIRD|HOT BIRD|W2A|KONNECT)/,'comms-geo','eu',  'Eutelsat'],
  [/^(ECHOSTAR|DIRECTV|SPACEWAY|NIMIQ|ANIK|CIEL)/,'comms-geo','us','EchoStar / DirecTV'],
  [/^(VIASAT|WILDBLUE)/,                   'comms-geo',  'us',   'Viasat'],
  [/^INMARSAT/,                            'comms-geo',  'uk',   'Inmarsat / Viasat'],
  [/^TDRS/,                                'comms-geo',  'us',   'NASA SCaN'],
  [/^(CHINASAT|ZHONGXING|APSTAR|ASIASAT|TIANLIAN|SINOSAT)/,
                                           'comms-geo',  'cn',   'China Satcom'],
  [/^(EXPRESS|YAMAL|LUCH|GONETS|GAZPROM)/, 'comms-geo',  'ru',   'RSCC / Gazprom'],
  [/^(JCSAT|SUPERBIRD|BSAT|HORIZONS)/,     'comms-geo',  'jp',   'SKY Perfect JSAT'],
  [/^(GSAT-|CMS-|HYLAS)/,                  'comms-geo',  'in',   'ISRO / INSAT'],
  [/^(ARABSAT|BADR|NILESAT|ES.HAIL|YAHSAT|AL YAH|TURKSAT|AMOS|THURAYA|PAKSAT|BANGABANDHU|AZERSPACE|HELLAS|HISPASAT|AMAZONAS|STAR ONE|TELKOM|MEASAT|THAICOM|PALAPA|KOREASAT|VINASAT|LAOSAT|OPTUS|NBN|SKY MUSTER|TELSTAR|BRISAT|NUSANTARA)/,
                                           'comms-geo',  'other','National / regional operator'],
];

/** Rule operators that only say "somebody else": GCAT's real owner is better. */
const GENERIC_OPERATORS = new Set(['Commercial imaging', 'National / regional operator']);

const STATE_TO_OWNER = {
  US: 'us', CN: 'cn', HK: 'cn', RU: 'ru', SU: 'ru', UK: 'uk', J: 'jp', IN: 'in',
  ...Object.fromEntries(('F D I E L FI GR NL B S DK P AT HU CZ PL BG RO SI SK IE EE LT LV HR CY MT N CH IS MC UA '
    + 'I-ESA I-EU I-EUM I-EUT I-ESRO').split(' ').map((c) => [c, 'eu'])),
};

/** GCAT state code → country filter id. Other I-* codes are international bodies. */
function ownerFromState(state) {
  if (!state) return null;
  return STATE_TO_OWNER[state] || (state.startsWith('I-') ? 'intl' : 'other');
}

/** GCAT category + class → our category ids. First of two categories wins. */
function categoryFromGcat(g, orbitClass) {
  const c = (g.category || '').replace(/[?*]/g, '').split('/')[0];
  if (!c) return null;
  if (c === 'NAV') return 'navigation';
  if (c === 'MET' || c === 'MET-RO') return 'weather';
  if (c === 'SS') return 'station';
  if (/D/.test(g.class || '')) return 'military';
  if (c === 'COM') {
    if (g.class === 'A') return 'tech'; // amateur-radio cubesats
    return orbitClass === 'LEO' ? 'comms-leo' : 'comms-geo';
  }
  if (['IMG', 'IMG-R', 'EOSCI', 'GEOD', 'SIG'].includes(c)) return 'earth';
  if (['AST', 'SCI', 'BIO', 'MGRAV', 'PLAN'].includes(c)) return 'science';
  return 'tech';
}

/**
 * Name rules first (they are hand-checked), then GCAT, then the CelesTrak group.
 * GCAT also fills in the country or operator where a rule left it open.
 */
function classify(name, group, g, orbitClass) {
  const n = name.toUpperCase().trim();
  const gcatOwner = ownerFromState(g?.state);
  for (const [re, cat, owner, operator] of RULES) {
    if (!re.test(n)) continue;
    return {
      cat,
      owner: owner === 'other' && gcatOwner ? gcatOwner : owner,
      operator: GENERIC_OPERATORS.has(operator) && g?.owner ? g.owner : operator,
      by: 'rule',
    };
  }
  if (group === 'glo-ops') return { cat: 'navigation', owner: 'ru', operator: 'Roscosmos / GLONASS', by: 'group' };
  const gcatCat = g ? categoryFromGcat(g, orbitClass) : null;
  const byGroup = { military: 'military', geo: 'comms-geo', science: 'science', weather: 'weather', resource: 'earth' }[group];
  return {
    cat: gcatCat || byGroup || 'tech',
    owner: gcatOwner || 'other',
    operator: g?.owner || 'Undisclosed',
    by: gcatCat ? 'gcat' : 'group',
  };
}

// --------------------------------------------------------------- orbit class

const MU = 398600.4418; // km^3/s^2
const RE = 6378.137;    // km

/** Orbit height and class from mean motion (rev/day), eccentricity and inclination (degrees). */
function orbitOf(meanMotion, ecc, inc) {
  if (!meanMotion) return null;
  const n = (meanMotion * 2 * Math.PI) / 86400;          // rad/s
  const a = Math.cbrt(MU / (n * n));                     // km
  const apogee = a * (1 + ecc) - RE;
  const perigee = a * (1 - ecc) - RE;
  let cls = 'LEO';
  if (ecc > 0.25) cls = 'HEO';
  else if (apogee > 34000) cls = 'GEO';
  else if (apogee > 2000) cls = 'MEO';
  return { a, ecc, inc, apogee, perigee, cls };
}

/** The hand-researched dossier that covers a satellite, by NORAD number or constellation prefix. */
function dossierMatcher(dossiers) {
  const byNorad = new Map(dossiers.filter((d) => d.norad != null).map((d) => [d.norad, d]));
  const byPrefix = dossiers.filter((d) => d.norad == null && d.matchPrefix);
  return (norad, name, group) => byNorad.get(norad)
    || byPrefix.find((d) => name.toUpperCase().startsWith(d.matchPrefix)
        && (!d.matchGroup || d.matchGroup === group));
}

module.exports = { CATEGORIES, OWNERS, classify, orbitOf, dossierMatcher };
