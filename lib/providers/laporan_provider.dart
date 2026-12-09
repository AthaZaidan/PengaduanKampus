import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/app_user.dart';
import '../models/laporan.dart';
import '../services/laporan_repository.dart';

class LaporanProvider extends ChangeNotifier {
  /// Repository kosong hanya untuk pengujian unit tanpa layanan Firebase.
  LaporanProvider({this._repository});
  static final LaporanProvider shared = LaporanProvider(
    repository: FirebaseLaporanRepository(),
  );
  final LaporanRepository? _repository;
  final List<Laporan> _laporanList = [];
  final List<Laporan> _laporanKampus = [];
  StreamSubscription<HasilSinkronisasi>? _subscription;
  StreamSubscription<List<Laporan>>? _kampusSubscription;
  AppUser? _user;
  int _sesi = 0;
  bool memuat = false;
  bool menyimpan = false;
  bool dariCache = false;
  String? galat;
  bool get menggunakanFirebase => _repository != null;

  void hubungkan(AppUser user) {
    if (_repository == null) return;
    putuskan();
    _user = user;
    final sesi = _sesi;
    memuat = true;
    _subscription = _repository
        .pantau(user)
        .listen(
          (hasil) {
            if (sesi != _sesi) return;
            _laporanList
              ..clear()
              ..addAll(hasil.laporan);
            _sinkronkanDukungan();
            dariCache = hasil.dariCache;
            memuat = false;
            galat = null;
            notifyListeners();
          },
          onError: (Object error) {
            if (sesi != _sesi) return;
            memuat = false;
            galat = pesanGalatFirebase(error);
            _laporanList.clear();
            notifyListeners();
          },
        );
    _kampusSubscription = _repository.pantauKampus().listen(
      (daftar) {
        if (sesi != _sesi) return;
        _laporanKampus
          ..clear()
          ..addAll(daftar);
        _sinkronkanDukungan();
        notifyListeners();
      },
      onError: (_) {},
    );
  }

  void cobaLagi() {
    final user = _user;
    if (user != null) {
      hubungkan(user);
      notifyListeners();
    }
  }

  void putuskan() {
    _sesi++;
    _subscription?.cancel();
    _subscription = null;
    _kampusSubscription?.cancel();
    _kampusSubscription = null;
    _user = null;
    _laporanList.clear();
    _laporanKampus.clear();
    memuat = false;
    menyimpan = false;
    dariCache = false;
    galat = null;
  }

  @override
  void dispose() {
    putuskan();
    super.dispose();
  }

  List<Laporan> get laporanList => List.unmodifiable(_laporanList);

  List<Laporan> get laporanKampusAktif {
    final sumber = _repository == null ? _laporanList : _laporanKampus;
    return List.unmodifiable(sumber.where((l) => l.aktif));
  }

  Laporan? cari(String id) {
    for (final l in _laporanList) {
      if (l.id == id) return l;
    }
    return null;
  }

  Laporan? cariKampus(String id) {
    final lokal = cari(id);
    if (lokal != null) return lokal;
    for (final l in _laporanKampus) {
      if (l.id == id) return l;
    }
    return null;
  }

  bool bolehLihat(AppUser user, Laporan l) {
    if (untuk(user).any((e) => e.id == l.id)) return true;
    if (!user.peran.isPelapor) return false;
    return laporanKampusAktif.any((e) => e.id == l.id);
  }

  void _sinkronkanDukungan() {
    if (_laporanKampus.isEmpty) return;
    final peta = <String, List<String>>{
      for (final k in _laporanKampus) k.id: k.pendukungIds,
    };
    for (final l in _laporanList) {
      final p = peta[l.id];
      if (p != null) {
        l.pendukungIds
          ..clear()
          ..addAll(p);
      }
    }
  }

  List<Laporan> untuk(AppUser user) {
    if (user.peran.isAdmin) return laporanList;
    if (user.peran.isTeknisi) {
      return _laporanList.where((l) => l.teknisiId == user.uid).toList();
    }
    return _laporanList.where((l) => l.pelaporId == user.uid).toList();
  }

  List<Laporan> _dengan(StatusLaporan s) =>
      _laporanList.where((l) => l.status == s).toList();
  List<Laporan> get laporanMenunggu => _dengan(StatusLaporan.menunggu);
  List<Laporan> get laporanDiverifikasi => _dengan(StatusLaporan.diverifikasi);
  List<Laporan> get laporanDitugaskan => _dengan(StatusLaporan.ditugaskan);
  List<Laporan> get laporanDiproses => _dengan(StatusLaporan.diproses);
  List<Laporan> get laporanSelesai => _dengan(StatusLaporan.selesai);
  List<Laporan> get laporanDitolak => _dengan(StatusLaporan.ditolak);

  void _terapkan(Laporan laporan) {
    final i = _laporanList.indexWhere((l) => l.id == laporan.id);
    if (i < 0) {
      _laporanList.insert(0, laporan);
    } else if (_laporanList[i].revisi <= laporan.revisi) {
      _laporanList[i] = laporan;
    }
    _laporanList.sort((a, b) => b.tanggalLapor.compareTo(a.tanggalLapor));
  }

  Future<T> _simpan<T>(Future<T> Function(int sesi) aksi) async {
    if (menyimpan) throw StateError('Masih menyimpan perubahan sebelumnya.');
    if (_user == null) throw StateError('Silakan masuk kembali.');
    final sesi = _sesi;
    menyimpan = true;
    galat = null;
    notifyListeners();
    try {
      return await aksi(sesi);
    } catch (error) {
      if (sesi == _sesi) galat = pesanGalatFirebase(error);
      rethrow;
    } finally {
      if (sesi == _sesi) {
        menyimpan = false;
        notifyListeners();
      }
    }
  }

  void _cekSesi(int sesi) {
    if (sesi != _sesi) {
      throw StateError('Sesi berubah. Silakan muat ulang laporan.');
    }
  }

  Future<void> tambahLaporan(Laporan laporan) async {
    if (_repository == null) {
      _laporanList.insert(0, laporan);
      notifyListeners();
      return;
    }
    await _simpan((sesi) async {
      final hasil = await _repository.tambah(laporan);
      _cekSesi(sesi);
      _terapkan(hasil);
    });
  }

  Future<bool> _ubah(
    String id,
    bool Function(Laporan) perubahan, {
    List<Uint8List> fotoSesudah = const [],
  }) async {
    final l = cari(id);
    if (l == null) return false;
    if (_repository == null) {
      final ok = perubahan(l);
      if (ok) {
        l.fotoSesudah.addAll(fotoSesudah);
        notifyListeners();
      }
      return ok;
    }
    return _simpan((sesi) async {
      final hasil = await _repository.ubah(
        l,
        perubahan,
        fotoSesudah: fotoSesudah,
      );
      _cekSesi(sesi);
      if (hasil == null) return false;
      _terapkan(hasil);
      return true;
    });
  }

  void _catat(
    Laporan l,
    StatusLaporan status, {
    required String oleh,
    String? catatanDefault,
    String? catatan,
  }) {
    final bersih = catatan?.trim();
    final ada = bersih != null && bersih.isNotEmpty;
    l.status = status;
    if (ada) l.catatanAdmin = bersih;
    l.riwayat.add(
      RiwayatStatus(
        status: status,
        waktu: DateTime.now(),
        oleh: oleh,
        catatan: ada ? bersih : catatanDefault,
      ),
    );
  }

  Future<bool> verifikasi(String id, {required String oleh, String? catatan}) =>
      _ubah(id, (l) {
        if (l.status != StatusLaporan.menunggu) return false;
        _catat(
          l,
          StatusLaporan.diverifikasi,
          oleh: oleh,
          catatan: catatan,
          catatanDefault: 'Laporan dinyatakan valid.',
        );
        return true;
      });

  Future<bool> tolak(
    String id, {
    required String oleh,
    required String alasan,
  }) => _ubah(id, (l) {
    if (alasan.trim().isEmpty ||
        (l.status != StatusLaporan.menunggu &&
            l.status != StatusLaporan.diverifikasi)) {
      return false;
    }
    _catat(l, StatusLaporan.ditolak, oleh: oleh, catatan: alasan);
    return true;
  });

  Future<bool> tugaskan(
    String id, {
    required String teknisiId,
    required String teknisiNama,
    required String oleh,
    String? catatan,
  }) => _ubah(id, (l) {
    if (teknisiId.trim().isEmpty ||
        (l.status != StatusLaporan.diverifikasi &&
            l.status != StatusLaporan.ditugaskan)) {
      return false;
    }
    final ganti = l.status == StatusLaporan.ditugaskan;
    l.teknisiId = teknisiId;
    l.teknisiNama = teknisiNama;
    _catat(
      l,
      StatusLaporan.ditugaskan,
      oleh: oleh,
      catatan: catatan,
      catatanDefault: ganti
          ? 'Teknisi diganti menjadi $teknisiNama.'
          : 'Ditugaskan kepada $teknisiNama.',
    );
    return true;
  });

  Future<bool> mulaiKerja(String id, {required String oleh, String? catatan}) =>
      _ubah(id, (l) {
        if (l.status != StatusLaporan.ditugaskan) return false;
        _catat(
          l,
          StatusLaporan.diproses,
          oleh: oleh,
          catatan: catatan,
          catatanDefault: 'Teknisi mulai mengerjakan.',
        );
        return true;
      });

  Future<bool> selesaikan(
    String id, {
    required String oleh,
    String? catatan,
    List<Uint8List> fotoSesudah = const [],
  }) => _ubah(id, (l) {
    if (l.status != StatusLaporan.diproses) return false;
    _catat(
      l,
      StatusLaporan.selesai,
      oleh: oleh,
      catatan: catatan,
      catatanDefault: 'Pekerjaan selesai.',
    );
    return true;
  }, fotoSesudah: fotoSesudah);

  Future<bool> konfirmasi(String id, {required String oleh}) => _ubah(id, (l) {
    if (l.status != StatusLaporan.selesai || l.dikonfirmasi) return false;
    l.dikonfirmasi = true;
    _catat(
      l,
      StatusLaporan.selesai,
      oleh: oleh,
      catatanDefault: 'Pelapor mengonfirmasi hasil perbaikan.',
    );
    return true;
  });

  Future<bool> bukaUlang(
    String id, {
    required String oleh,
    required String alasan,
  }) => _ubah(id, (l) {
    if (l.status != StatusLaporan.selesai ||
        l.dikonfirmasi ||
        l.teknisiId == null ||
        alasan.trim().isEmpty) {
      return false;
    }
    _catat(
      l,
      StatusLaporan.diproses,
      oleh: oleh,
      catatan: alasan,
      catatanDefault: 'Pelapor meminta pemeriksaan ulang.',
    );
    return true;
  });

  /// Kompatibilitas pengujian; aturan server tetap membatasi transisi per peran.
  Future<void> updateStatus(
    String id,
    StatusLaporan status, {
    String? catatan,
    String oleh = 'Admin',
  }) async {
    await _ubah(id, (l) {
      if (l.status == status) return false;
      _catat(l, status, oleh: oleh, catatan: catatan);
      return true;
    });
  }

  Future<bool> toggleDukungan(String id, {required String uid}) async {
    final target = cariKampus(id);
    if (target == null || !target.aktif || target.pelaporId == uid) {
      return false;
    }
    if (_repository == null) {
      if (target.pendukungIds.contains(uid)) {
        target.pendukungIds.remove(uid);
      } else {
        target.pendukungIds.add(uid);
      }
      notifyListeners();
      return true;
    }
    return _simpan((sesi) async {
      final terbaru = await _repository.toggleDukungan(id, uid);
      _cekSesi(sesi);
      for (final l in _laporanKampus) {
        if (l.id == id) {
          l.pendukungIds
            ..clear()
            ..addAll(terbaru);
        }
      }
      final lokal = cari(id);
      if (lokal != null) {
        lokal.pendukungIds
          ..clear()
          ..addAll(terbaru);
      }
      notifyListeners();
      return true;
    });
  }

  static final _kataUmum = <String>{
    'yang',
    'dan',
    'atau',
    'dari',
    'untuk',
    'pada',
    'dengan',
    'tidak',
    'bisa',
    'rusak',
    'mati',
    'berfungsi',
    'gedung',
    'lantai',
    'ruang',
    'ruangan',
  };

  static Set<String> _tokenKata(String teks) {
    return RegExp(r'[a-z0-9]+')
        .allMatches(teks.toLowerCase())
        .map((m) => m.group(0)!)
        .where((w) => w.length >= 3 && !_kataUmum.contains(w))
        .toSet();
  }

  /// Mencari laporan aktif di kampus yang berpotensi duplikat berdasarkan
  /// kode aset, lokasi, kategori, atau kemiripan judul.
  List<Laporan> cariPotensiDuplikat({
    required String judul,
    required String lokasi,
    required KategoriKerusakan kategori,
    String? kodeAset,
    String? excludeId,
  }) {
    final kodeBersih = kodeAset?.trim().toUpperCase();
    final lokasiBersih = lokasi.trim().toLowerCase();
    final judulBersih = judul.trim().toLowerCase();
    if ((kodeBersih == null || kodeBersih.isEmpty) &&
        lokasiBersih.length < 3 &&
        judulBersih.length < 4) {
      return const [];
    }

    final tokenLokasi = _tokenKata(lokasiBersih);
    final tokenJudul = _tokenKata(judulBersih);
    final skorList = <({Laporan laporan, int skor})>[];

    for (final l in laporanKampusAktif) {
      if (excludeId != null && l.id == excludeId) continue;

      int skor = 0;
      final kodeL = l.kodeAset?.trim().toUpperCase();
      if (kodeBersih != null &&
          kodeBersih.isNotEmpty &&
          kodeL != null &&
          kodeL == kodeBersih) {
        skor += 100;
      }

      final lLokasi = l.lokasi.trim().toLowerCase();
      final lokasiMirip =
          lokasiBersih.length >= 3 &&
          (lLokasi.contains(lokasiBersih) ||
              lokasiBersih.contains(lLokasi) ||
              tokenLokasi.intersection(_tokenKata(lLokasi)).isNotEmpty);

      if (lokasiMirip && l.kategori == kategori) {
        skor += 40;
      }

      final temuJudul = tokenJudul.intersection(_tokenKata(l.judul)).length;
      if (temuJudul >= 2) {
        skor += 25 + temuJudul * 5;
      } else if (temuJudul == 1 && lokasiMirip) {
        skor += 20;
      }

      if (skor >= 40) {
        skorList.add((laporan: l, skor: skor));
      }
    }

    skorList.sort((a, b) {
      final bedaSkor = b.skor.compareTo(a.skor);
      if (bedaSkor != 0) return bedaSkor;
      final bedaDukungan =
          b.laporan.jumlahDukungan.compareTo(a.laporan.jumlahDukungan);
      if (bedaDukungan != 0) return bedaDukungan;
      return b.laporan.tanggalLapor.compareTo(a.laporan.tanggalLapor);
    });

    return skorList.take(3).map((e) => e.laporan).toList();
  }

  String generateId() =>
      _repository?.generateId() ??
      'RPT-${(_laporanList.length + 1).toString().padLeft(3, '0')}';
}
