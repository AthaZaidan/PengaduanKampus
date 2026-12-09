import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

import 'foto_firestore_service.dart';
import 'foto_lokal_service.dart';

import '../models/app_user.dart';
import '../models/laporan.dart';

class HasilSinkronisasi {
  final List<Laporan> laporan;
  final bool dariCache;
  const HasilSinkronisasi(this.laporan, {this.dariCache = false});
}

abstract class LaporanRepository {
  String generateId();
  Stream<HasilSinkronisasi> pantau(AppUser user);
  Stream<List<Laporan>> pantauKampus();
  Future<Laporan> tambah(Laporan laporan);
  Future<Laporan?> ubah(
    Laporan sebelumnya,
    bool Function(Laporan) perubahan, {
    List<Uint8List> fotoSesudah = const [],
  });
  Future<List<String>> toggleDukungan(String laporanId, String uid);
}

/// Transaksi membaca ulang dokumen server dan menolak revisi yang sudah usang.
/// Foto diubah menjadi base64 dan disimpan di Firestore sebelum transaksi;
/// UI sukses setelah commit server.
class FirebaseLaporanRepository implements LaporanRepository {
  FirebaseFirestore get _db => FirebaseFirestore.instance;
  CollectionReference<Map<String, dynamic>> get _koleksi =>
      _db.collection('laporan');
  CollectionReference<Map<String, dynamic>> get _koleksiKampus =>
      _db.collection('laporan_kampus');
  String get _uid => FirebaseAuth.instance.currentUser!.uid;

  @override
  String generateId() => _koleksi.doc().id;

  Map<String, dynamic> _ringkasanKampus(Laporan l) => {
    'judul': l.judul,
    'deskripsi': l.deskripsi,
    'lokasi': l.lokasi,
    'kodeAset': l.kodeAset,
    'kategori': l.kategori.name,
    'prioritas': l.prioritas.name,
    'pelapor': l.pelapor,
    'pelaporId': l.pelaporId,
    'tanggalLapor': Timestamp.fromDate(l.tanggalLapor),
    'status': l.status.name,
    'pendukungIds': l.pendukungIds,
    'updatedAt': FieldValue.serverTimestamp(),
  };

  @override
  Stream<List<Laporan>> pantauKampus() {
    return _koleksiKampus
        .where(
          'status',
          whereIn: [
            StatusLaporan.menunggu.name,
            StatusLaporan.diverifikasi.name,
            StatusLaporan.ditugaskan.name,
            StatusLaporan.diproses.name,
          ],
        )
        .snapshots()
        .map((snap) {
          final daftar = snap.docs.map((d) {
            final data = d.data();
            return Laporan(
              id: d.id,
              judul: data['judul'] as String? ?? '',
              deskripsi: data['deskripsi'] as String? ?? '',
              lokasi: data['lokasi'] as String? ?? '',
              kodeAset: data['kodeAset'] as String?,
              kategori: KategoriKerusakan.values.byName(
                data['kategori'] as String? ?? 'lainnya',
              ),
              prioritas: PrioritasLaporan.values.byName(
                data['prioritas'] as String? ?? 'sedang',
              ),
              pelapor: data['pelapor'] as String? ?? 'Pengguna',
              pelaporId: data['pelaporId'] as String?,
              tanggalLapor:
                  (data['tanggalLapor'] as Timestamp?)?.toDate() ??
                  DateTime.now(),
              status: StatusLaporan.values.byName(
                data['status'] as String? ?? 'menunggu',
              ),
              pendukungIds: List<String>.from(
                data['pendukungIds'] as List? ?? [],
              ),
            );
          }).toList()
            ..sort((a, b) => b.tanggalLapor.compareTo(a.tanggalLapor));
          return daftar;
        });
  }

  @override
  Stream<HasilSinkronisasi> pantau(AppUser user) {
    Query<Map<String, dynamic>> query = _koleksi;
    if (user.peran.isTeknisi) {
      query = query.where('teknisiId', isEqualTo: user.uid);
    } else if (!user.peran.isAdmin) {
      query = query.where('pelaporId', isEqualTo: user.uid);
    }
    return query.snapshots(includeMetadataChanges: true).map((snap) {
      final daftar =
          snap.docs.map((d) => Laporan.fromFirestore(d.id, d.data())).toList()
            ..sort((a, b) => b.tanggalLapor.compareTo(a.tanggalLapor));
      return HasilSinkronisasi(daftar, dariCache: snap.metadata.isFromCache);
    });
  }

  Future<List<String>> _simpanFoto(
    Laporan l,
    List<Uint8List> foto,
    String jenis,
  ) async {
    final paths = <String>[];
    try {
      for (final bytes in foto) {
        FotoFirestoreService.validasi(bytes);
        final nama = _koleksi.doc().id;
        final path = 'laporan/${l.pelaporId}/${l.id}/$jenis/$_uid/$nama';
        await FotoFirestoreService.instance.simpan(
          path,
          bytes,
          uploaderId: _uid,
        );
        paths.add(path);
      }
      return paths;
    } catch (_) {
      await _bersihkan(paths);
      rethrow;
    }
  }

  Future<void> _bersihkan(List<String> paths) async {
    for (final path in paths) {
      try {
        await FotoFirestoreService.instance.hapus(path);
      } catch (_) {
        // Pembersihan bersifat best effort; jangan menutupi galat utama.
      }
    }
  }

  @override
  Future<Laporan> tambah(Laporan laporan) async {
    final ref = _koleksi.doc(laporan.id);
    // Retry dari form yang sama memakai id yang sama sehingga tidak menggandakan laporan.
    final sudah = await ref.get(const GetOptions(source: Source.server));
    if (sudah.exists) {
      throw StateError(
        'Laporan ini sudah terkirim. Periksa daftar laporan, lalu hapus draf lama jika masih tampil.',
      );
    }
    final foto = <Uint8List>[...laporan.foto];
    for (final path in laporan.fotoPaths) {
      if (!path.startsWith('draf/$_uid/')) {
        throw StateError('Lampiran draf tidak valid.');
      }
      final bytes = await FotoLokalService.instance.baca(path);
      if (bytes == null) {
        throw StateError(
          'Foto draf tidak ada di perangkat ini. Hapus lampiran yang tidak tersedia atau pilih ulang fotonya.',
        );
      }
      foto.add(bytes);
    }
    if (foto.length > 3) throw StateError('Maksimal tiga foto laporan.');
    final paths = await _simpanFoto(laporan, foto, 'sebelum');
    final data = laporan.toFirestore()
      ..['fotoPaths'] = paths
      ..['createdAt'] = FieldValue.serverTimestamp()
      ..['updatedAt'] = FieldValue.serverTimestamp()
      ..['updatedBy'] = _uid;
    (data['riwayat'] as List).last['olehId'] = _uid;
    try {
      final hasil = await _db.runTransaction<Laporan>((tx) async {
        final snap = await tx.get(ref);
        if (snap.exists) {
          throw StateError(
            'Laporan ini sudah terkirim. Periksa daftar laporan terlebih dahulu.',
          );
        }
        final dibuat = Laporan.fromFirestore(laporan.id, data);
        tx.set(ref, data);
        tx.set(_koleksiKampus.doc(laporan.id), _ringkasanKampus(dibuat));
        return dibuat;
      });
      if (!hasil.fotoPaths.any(paths.contains)) await _bersihkan(paths);
      return hasil;
    } catch (e) {
      // Bila respons terputus, laporan mungkin sudah masuk; jangan hapus fotonya.
      if (!_koneksiTerputus(e)) await _bersihkan(paths);
      rethrow;
    }
  }

  bool _koneksiTerputus(Object e) =>
      e is FirebaseException &&
      (e.code == 'unavailable' || e.code == 'deadline-exceeded');

  @override
  Future<Laporan?> ubah(
    Laporan sebelumnya,
    bool Function(Laporan) perubahan, {
    List<Uint8List> fotoSesudah = const [],
  }) async {
    if (sebelumnya.fotoSesudahPaths.length + fotoSesudah.length > 3) {
      throw StateError('Maksimal tiga foto hasil penanganan.');
    }
    final paths = await _simpanFoto(sebelumnya, fotoSesudah, 'sesudah');
    try {
      final hasil = await _db.runTransaction<Laporan?>((tx) async {
        final ref = _koleksi.doc(sebelumnya.id);
        final snap = await tx.get(ref);
        if (!snap.exists) return null;
        final terkini = Laporan.fromFirestore(snap.id, snap.data()!);
        if (terkini.revisi != sebelumnya.revisi) {
          throw StateError(
            'Laporan baru saja diubah petugas lain. Periksa status terbaru, lalu coba lagi.',
          );
        }
        if (!perubahan(terkini)) return null;
        terkini.fotoSesudahPaths.addAll(paths);
        final data = terkini.toFirestore()
          ..['revisi'] = terkini.revisi + 1
          ..['updatedAt'] = FieldValue.serverTimestamp()
          ..['updatedBy'] = _uid;
        (data['riwayat'] as List).last['olehId'] = _uid;
        tx.update(ref, data);
        final ringkas = _ringkasanKampus(terkini)..remove('pendukungIds');
        tx.set(_koleksiKampus.doc(sebelumnya.id), ringkas, SetOptions(merge: true));
        return Laporan.fromFirestore(snap.id, data);
      });
      if (hasil == null) await _bersihkan(paths);
      return hasil;
    } catch (e) {
      if (!_koneksiTerputus(e)) await _bersihkan(paths);
      rethrow;
    }
  }

  @override
  Future<List<String>> toggleDukungan(String laporanId, String uid) async {
    final ref = _koleksiKampus.doc(laporanId);
    return _db.runTransaction<List<String>>((tx) async {
      final snap = await tx.get(ref);
      if (!snap.exists) {
        throw StateError('Laporan tidak ditemukan atau sudah tidak aktif.');
      }
      final data = snap.data()!;
      final status = data['status'] as String? ?? 'menunggu';
      if (status == StatusLaporan.selesai.name ||
          status == StatusLaporan.ditolak.name) {
        throw StateError('Laporan sudah selesai atau ditolak.');
      }
      if (data['pelaporId'] == uid) {
        throw StateError('Anda adalah pembuat laporan ini.');
      }
      final terkini = List<String>.from(data['pendukungIds'] as List? ?? []);
      if (terkini.contains(uid)) {
        terkini.remove(uid);
      } else {
        terkini.add(uid);
      }
      tx.update(ref, {'pendukungIds': terkini});
      return terkini;
    });
  }
}

String pesanGalatFirebase(Object error) {
  if (error is StateError) return error.message;
  if (error is FirebaseException) {
    switch (error.code) {
      case 'permission-denied':
      case 'unauthorized':
        return 'Akses ditolak. Periksa akun dan aturan akses Firebase.';
      case 'unavailable':
      case 'network-request-failed':
      case 'retry-limit-exceeded':
        return 'Belum tersimpan ke server. Periksa koneksi, lalu coba lagi.';
      case 'unauthenticated':
        return 'Sesi berakhir. Silakan masuk kembali.';
      case 'quota-exceeded':
        return 'Penyimpanan sementara tidak tersedia. Hubungi admin kampus.';
    }
  }
  return 'Gagal menyimpan ke Firebase. Silakan coba lagi.';
}
