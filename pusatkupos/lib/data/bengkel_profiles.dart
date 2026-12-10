/// Katalog jenis bengkel (spesialisasi) yang dapat dipilih pemilik.
///
/// Satu toko boleh memilih lebih dari satu jenis. Pilihan disimpan di
/// `store_settings.spesialisasi_json` sehingga ikut tersinkron ke perangkat
/// lain toko yang sama. Kode jenis juga dipakai sebagai nilai kolom
/// `kategori` pada tarif jasa (`harga_jasa`) dan barang (`stock_items`).
///
/// Katalog ini hanya memengaruhi tampilan (pilihan unit, contoh teks,
/// contoh jasa, dan pengelompokan). Aturan uang, stok, dan izin tidak
/// bergantung pada jenis bengkel.
library;

const bengkelRadiator = 'radiator';
const bengkelMesin = 'mesin';
const bengkelTransmisiKakiKaki = 'transmisi_kaki_kaki';
const bengkelKelistrikanAc = 'kelistrikan_ac';
const bengkelSpooringBalancing = 'spooring_balancing';
const bengkelBodyCat = 'body_cat';
const bengkelKacaAksesoris = 'kaca_aksesoris';
const bengkelBubut = 'bubut';
const bengkelKnalpot = 'knalpot';
const bengkelInjeksiEcu = 'injeksi_ecu';

/// Contoh jasa yang dapat dimasukkan ke daftar tarif. Harga tidak diisi
/// karena berbeda per daerah; pemilik mengisinya sendiri.
class JasaPreset {
  const JasaPreset(this.nama, {this.intervalBulan = 0});

  final String nama;

  /// Interval servis berkala untuk pengingat pelanggan; 0 berarti tidak
  /// berkala.
  final int intervalBulan;
}

class BengkelProfile {
  const BengkelProfile({
    required this.code,
    required this.label,
    required this.ringkas,
    required this.contohKeluhan,
    required this.unitTypes,
    required this.jasa,
  });

  final String code;
  final String label;
  final String ringkas;

  /// Dipakai sebagai contoh di kolom keluhan kasir/order.
  final String contohKeluhan;

  /// Jenis unit/komponen tambahan yang relevan untuk bengkel ini.
  final List<String> unitTypes;

  final List<JasaPreset> jasa;
}

const bengkelProfiles = <BengkelProfile>[
  BengkelProfile(
    code: bengkelRadiator,
    label: 'Radiator & pendingin',
    ringkas:
        'Servis, kuras, tambal, ganti core radiator, water pump, dan '
        'sistem pendingin mesin.',
    contohKeluhan: 'Radiator bocor, suhu mesin cepat naik',
    unitTypes: [unitRadiator, unitWaterPump],
    jasa: [
      JasaPreset('Servis radiator'),
      JasaPreset('Kuras radiator (kored)', intervalBulan: 6),
      JasaPreset('Tambal radiator'),
      JasaPreset('Ganti core radiator'),
      JasaPreset('Ganti tangki radiator'),
      JasaPreset('Ganti water pump'),
      JasaPreset('Ganti thermostat'),
      JasaPreset('Ganti selang radiator'),
      JasaPreset('Servis kipas radiator (extra fan)'),
    ],
  ),
  BengkelProfile(
    code: bengkelMesin,
    label: 'Mesin (engine / overhaul)',
    ringkas:
        'Turun mesin, ganti piston, skir klep, korter silinder, dan '
        'komponen pembakaran.',
    contohKeluhan: 'Mesin ngebul, tenaga berkurang, oli cepat habis',
    unitTypes: [unitMesin],
    jasa: [
      JasaPreset('Turun mesin (overhaul)'),
      JasaPreset('Ganti piston dan ring piston'),
      JasaPreset('Skir klep'),
      JasaPreset('Korter silinder'),
      JasaPreset('Ganti packing head'),
      JasaPreset('Ganti timing belt', intervalBulan: 24),
      JasaPreset('Tune up mesin', intervalBulan: 6),
      JasaPreset('Ganti oli mesin', intervalBulan: 3),
    ],
  ),
  BengkelProfile(
    code: bengkelTransmisiKakiKaki,
    label: 'Transmisi & kaki-kaki',
    ringkas:
        'Kemudi, suspensi (shockbreaker, per), roda, rem, serta '
        'transmisi manual dan matic/CVT.',
    contohKeluhan: 'Bunyi gluduk di roda depan saat lewat jalan rusak',
    unitTypes: [unitKakiKaki, unitTransmisi],
    jasa: [
      JasaPreset('Ganti shockbreaker depan'),
      JasaPreset('Ganti shockbreaker belakang'),
      JasaPreset('Ganti tie rod'),
      JasaPreset('Ganti ball joint'),
      JasaPreset('Ganti rack end'),
      JasaPreset('Ganti bushing arm'),
      JasaPreset('Ganti per / pegas'),
      JasaPreset('Servis rem (kampas dan setel)', intervalBulan: 6),
      JasaPreset('Ganti bearing roda'),
      JasaPreset('Servis power steering'),
      JasaPreset('Servis transmisi manual'),
      JasaPreset('Servis transmisi matic / CVT'),
      JasaPreset('Ganti oli transmisi', intervalBulan: 12),
      JasaPreset('Ganti kopling'),
    ],
  ),
  BengkelProfile(
    code: bengkelKelistrikanAc,
    label: 'Kelistrikan & AC',
    ringkas:
        'Kelistrikan bodi, pengisian (alternator, aki), ECU/sensor, '
        'pengapian, serta servis AC.',
    contohKeluhan: 'AC kurang dingin dan lampu indikator aki menyala',
    unitTypes: [unitKelistrikan, unitAc],
    jasa: [
      JasaPreset('Servis AC', intervalBulan: 6),
      JasaPreset('Isi freon AC'),
      JasaPreset('Ganti kompresor AC'),
      JasaPreset('Bersihkan evaporator AC', intervalBulan: 12),
      JasaPreset('Servis alternator / dinamo ampere'),
      JasaPreset('Servis dinamo starter'),
      JasaPreset('Ganti aki'),
      JasaPreset('Perbaikan kelistrikan bodi'),
      JasaPreset('Ganti busi', intervalBulan: 12),
      JasaPreset('Cek dan ganti sensor'),
    ],
  ),
  BengkelProfile(
    code: bengkelSpooringBalancing,
    label: 'Spooring & balancing',
    ringkas: 'Penyetelan sudut roda, keseimbangan ban, dan kestabilan laju.',
    contohKeluhan:
        'Setir bergetar di kecepatan tinggi dan mobil menarik ke '
        'kiri',
    unitTypes: [unitVelgBan],
    jasa: [
      JasaPreset('Spooring', intervalBulan: 6),
      JasaPreset('Balancing', intervalBulan: 6),
      JasaPreset('Spooring dan balancing', intervalBulan: 6),
      JasaPreset('Rotasi ban', intervalBulan: 6),
      JasaPreset('Bongkar pasang ban'),
      JasaPreset('Tambal ban'),
      JasaPreset('Isi nitrogen'),
      JasaPreset('Press velg'),
    ],
  ),
  BengkelProfile(
    code: bengkelBodyCat,
    label: 'Cat, ketok magic & body repair',
    ringkas:
        'Restorasi bodi akibat benturan, penyok, las sasis, dempul, '
        'hingga cat ulang (oven/duco).',
    contohKeluhan: 'Bumper depan penyok dan cat tergores',
    unitTypes: [unitPanelBodi],
    jasa: [
      JasaPreset('Ketok magic per panel'),
      JasaPreset('Cat ulang per panel'),
      JasaPreset('Cat full body'),
      JasaPreset('Dempul dan cat'),
      JasaPreset('Las sasis'),
      JasaPreset('Poles bodi'),
      JasaPreset('Perbaikan bumper'),
    ],
  ),
  BengkelProfile(
    code: bengkelKacaAksesoris,
    label: 'Kaca film & aksesoris',
    ringkas:
        'Pasang kaca film, ganti/perbaiki kaca retak, serta aksesoris '
        'interior dan eksterior.',
    contohKeluhan: 'Kaca depan retak terkena batu',
    unitTypes: [unitKaca],
    jasa: [
      JasaPreset('Pasang kaca film satu mobil'),
      JasaPreset('Pasang kaca film kaca depan'),
      JasaPreset('Ganti kaca depan'),
      JasaPreset('Perbaikan kaca retak'),
      JasaPreset('Pasang aksesoris interior'),
      JasaPreset('Pasang aksesoris eksterior'),
    ],
  ),
  BengkelProfile(
    code: bengkelBubut,
    label: 'Bubut (machining)',
    ringkas:
        'Bubut piringan rem, facing blok/head silinder, pembuatan '
        'bushing, dan komponen logam presisi.',
    contohKeluhan: 'Piringan rem bergelombang, rem bergetar',
    unitTypes: [unitPartBubut],
    jasa: [
      JasaPreset('Bubut piringan rem'),
      JasaPreset('Bubut tromol'),
      JasaPreset('Facing head silinder'),
      JasaPreset('Facing blok mesin'),
      JasaPreset('Pembuatan bushing'),
      JasaPreset('Bubut as / poros'),
    ],
  ),
  BengkelProfile(
    code: bengkelKnalpot,
    label: 'Knalpot (exhaust)',
    ringkas:
        'Perbaikan, penggantian, dan modifikasi header, pipa, '
        'resonator, hingga muffler.',
    contohKeluhan: 'Knalpot bocor dan suara mesin keras',
    unitTypes: [unitKnalpot],
    jasa: [
      JasaPreset('Las knalpot bocor'),
      JasaPreset('Ganti muffler'),
      JasaPreset('Ganti resonator'),
      JasaPreset('Pasang header'),
      JasaPreset('Ganti pipa knalpot'),
      JasaPreset('Modifikasi knalpot'),
    ],
  ),
  BengkelProfile(
    code: bengkelInjeksiEcu,
    label: 'Injeksi & ECU tuning',
    ringkas:
        'Bersihkan injector ultrasonik, scan diagnostik, dan remap '
        'ECU.',
    contohKeluhan: 'Lampu check engine menyala, mesin brebet',
    unitTypes: [unitEcuInjektor],
    jasa: [
      JasaPreset('Scan diagnostik (OBD)'),
      JasaPreset('Bersihkan injector ultrasonik', intervalBulan: 12),
      JasaPreset('Bersihkan throttle body', intervalBulan: 12),
      JasaPreset('Remap ECU'),
      JasaPreset('Reset / kalibrasi ECU'),
      JasaPreset('Ganti sensor injeksi'),
    ],
  ),
];

BengkelProfile? bengkelProfileOf(String? code) {
  if (code == null) return null;
  for (final profile in bengkelProfiles) {
    if (profile.code == code) return profile;
  }
  return null;
}

/// Nama kategori untuk tampilan. Kode tak dikenal ditampilkan apa adanya;
/// kosong berarti "Umum".
String kategoriLabel(String? code) {
  final clean = (code ?? '').trim();
  if (clean.isEmpty) return 'Umum';
  return bengkelProfileOf(clean)?.label ?? clean;
}

/// Mengurutkan dan membuang kode yang tidak dikenal atau ganda.
List<String> normalizeSpesialisasi(Iterable<Object?> raw) {
  final wanted = {for (final item in raw) '$item'.trim()};
  return [
    for (final profile in bengkelProfiles)
      if (wanted.contains(profile.code)) profile.code,
  ];
}

/// Profil yang dipilih; bila belum ada pilihan, seluruh profil dianggap
/// relevan agar aplikasi tidak menyembunyikan pilihan apa pun.
List<BengkelProfile> activeBengkelProfiles(List<String> spesialisasi) {
  if (spesialisasi.isEmpty) return bengkelProfiles;
  return [
    for (final profile in bengkelProfiles)
      if (spesialisasi.contains(profile.code)) profile,
  ];
}

String contohKeluhanFor(List<String> spesialisasi) {
  if (spesialisasi.isEmpty) return 'Contoh: mesin cepat panas';
  final profile = bengkelProfileOf(spesialisasi.first);
  return 'Contoh: ${(profile?.contohKeluhan ?? 'mesin cepat panas').toLowerCase()}';
}

// ---------------------------------------------------------------------------
// Jenis unit / komponen yang diservis.
// ---------------------------------------------------------------------------

const unitMobil = 'MOBIL';
const unitMotorLengkap = 'MOTOR_LENGKAP';
const unitPartMobil = 'PART_MOBIL';
const unitPartMotor = 'PART_MOTOR';
const unitSparepart = 'SPAREPART';
const unitRadiator = 'RADIATOR_ONLY';
const unitWaterPump = 'WATER_PUMP';
const unitMesin = 'MESIN';
const unitKakiKaki = 'KAKI_KAKI';
const unitTransmisi = 'TRANSMISI';
const unitKelistrikan = 'KELISTRIKAN';
const unitAc = 'AC';
const unitVelgBan = 'VELG_BAN';
const unitPanelBodi = 'PANEL_BODI';
const unitKaca = 'KACA';
const unitPartBubut = 'PART_BUBUT';
const unitKnalpot = 'KNALPOT';
const unitEcuInjektor = 'ECU_INJEKTOR';

class UnitTypeInfo {
  const UnitTypeInfo({
    required this.code,
    required this.label,
    this.kendaraan = false,
    this.komponenLabel = 'Tipe/merek komponen',
    this.komponenHint = 'Contoh: Denso',
    this.keteranganHint = 'Contoh: sisi kiri depan',
  });

  final String code;
  final String label;

  /// Kendaraan utuh (punya nomor polisi). Komponen lepas tidak wajib.
  final bool kendaraan;

  /// Label kolom `tipe_radiator` (dipakai umum sebagai tipe komponen).
  final String komponenLabel;
  final String komponenHint;

  /// Contoh isi kolom `label_radiator` (keterangan komponen).
  final String keteranganHint;
}

const unitTypeInfos = <UnitTypeInfo>[
  UnitTypeInfo(code: unitMobil, label: 'Mobil', kendaraan: true),
  UnitTypeInfo(code: unitMotorLengkap, label: 'Motor lengkap', kendaraan: true),
  UnitTypeInfo(
    code: unitRadiator,
    label: 'Radiator saja',
    komponenLabel: 'Tipe/merek radiator',
    keteranganHint: 'Contoh: radiator depan',
  ),
  UnitTypeInfo(
    code: unitWaterPump,
    label: 'Water pump',
    komponenLabel: 'Tipe/merek water pump',
    komponenHint: 'Contoh: Aisin',
  ),
  UnitTypeInfo(
    code: unitMesin,
    label: 'Mesin / head silinder',
    komponenLabel: 'Kode mesin',
    komponenHint: 'Contoh: 2NR-FE',
    keteranganHint: 'Contoh: blok mesin saja',
  ),
  UnitTypeInfo(
    code: unitKakiKaki,
    label: 'Komponen kaki-kaki',
    komponenLabel: 'Nama/merek komponen',
    komponenHint: 'Contoh: shockbreaker KYB',
    keteranganHint: 'Contoh: kiri depan',
  ),
  UnitTypeInfo(
    code: unitTransmisi,
    label: 'Transmisi / gearbox',
    komponenLabel: 'Tipe transmisi',
    komponenHint: 'Contoh: CVT, matic 4 percepatan',
  ),
  UnitTypeInfo(
    code: unitKelistrikan,
    label: 'Komponen kelistrikan',
    komponenLabel: 'Nama/merek komponen',
    komponenHint: 'Contoh: alternator Denso',
  ),
  UnitTypeInfo(
    code: unitAc,
    label: 'Komponen AC',
    komponenLabel: 'Nama/merek komponen',
    komponenHint: 'Contoh: kompresor Sanden',
  ),
  UnitTypeInfo(
    code: unitVelgBan,
    label: 'Velg / ban',
    komponenLabel: 'Ukuran ban/velg',
    komponenHint: 'Contoh: 185/65 R15',
    keteranganHint: 'Contoh: 4 roda',
  ),
  UnitTypeInfo(
    code: unitPanelBodi,
    label: 'Panel bodi',
    komponenLabel: 'Bagian bodi',
    komponenHint: 'Contoh: bumper depan',
    keteranganHint: 'Contoh: warna putih mutiara',
  ),
  UnitTypeInfo(
    code: unitKaca,
    label: 'Kaca',
    komponenLabel: 'Bagian kaca',
    komponenHint: 'Contoh: kaca depan',
  ),
  UnitTypeInfo(
    code: unitPartBubut,
    label: 'Part bubut',
    komponenLabel: 'Nama part',
    komponenHint: 'Contoh: piringan rem',
    keteranganHint: 'Contoh: sepasang depan',
  ),
  UnitTypeInfo(
    code: unitKnalpot,
    label: 'Knalpot',
    komponenLabel: 'Bagian knalpot',
    komponenHint: 'Contoh: muffler',
  ),
  UnitTypeInfo(
    code: unitEcuInjektor,
    label: 'ECU / injector',
    komponenLabel: 'Nama/merek komponen',
    komponenHint: 'Contoh: injector Bosch',
    keteranganHint: 'Contoh: 4 injector',
  ),
  UnitTypeInfo(code: unitPartMobil, label: 'Part mobil'),
  UnitTypeInfo(code: unitPartMotor, label: 'Part motor'),
  UnitTypeInfo(code: unitSparepart, label: 'Sparepart'),
];

UnitTypeInfo unitTypeInfoOf(String code) {
  for (final info in unitTypeInfos) {
    if (info.code == code) return info;
  }
  return UnitTypeInfo(code: code, label: code);
}

/// Pilihan jenis unit untuk formulir: kendaraan utuh selalu tersedia,
/// komponen khusus mengikuti jenis bengkel yang dipilih, dan part umum di
/// akhir. Bila [current] (nilai unit yang sedang diubah) tidak termasuk,
/// tetap ditampilkan agar nilainya tidak hilang.
List<UnitTypeInfo> unitTypeChoices(
  List<String> spesialisasi, {
  String? current,
}) {
  final special = <String>{
    for (final profile in activeBengkelProfiles(spesialisasi))
      ...profile.unitTypes,
  };
  final codes = <String>{
    unitMobil,
    unitMotorLengkap,
    for (final info in unitTypeInfos)
      if (special.contains(info.code)) info.code,
    unitPartMobil,
    unitPartMotor,
    unitSparepart,
    if (current != null && current.isNotEmpty) current,
  };
  return [for (final code in codes) unitTypeInfoOf(code)];
}
