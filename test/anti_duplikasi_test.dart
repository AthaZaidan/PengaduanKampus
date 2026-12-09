import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pengaduan_kampus/models/app_user.dart';
import 'package:pengaduan_kampus/models/filter_laporan.dart';
import 'package:pengaduan_kampus/models/laporan.dart';
import 'package:pengaduan_kampus/providers/laporan_provider.dart';
import 'package:pengaduan_kampus/screens/shared/detail_laporan_page.dart';
import 'package:pengaduan_kampus/screens/user/buat_laporan_page.dart';

const _pelapor2 = AppUser(
  uid: 'user-2',
  nama: 'Mahasiswa Dua',
  email: 'dua@kampus.id',
  peran: PeranPengguna.mahasiswa,
);

Laporan _buatLaporan(
  String id, {
  String judul = 'Proyektor Ruang 301 Mati',
  String lokasi = 'Gedung 2 Ruang 301',
  String? kodeAset,
  KategoriKerusakan kategori = KategoriKerusakan.fasilitas,
  StatusLaporan status = StatusLaporan.menunggu,
  String pelaporId = 'user-1',
  List<String>? pendukungIds,
}) {
  return Laporan(
    id: id,
    judul: judul,
    deskripsi: 'Tidak menyala saat kuliah pagi.',
    lokasi: lokasi,
    kodeAset: kodeAset,
    kategori: kategori,
    prioritas: PrioritasLaporan.sedang,
    pelapor: 'Mahasiswa Satu',
    pelaporId: pelaporId,
    tanggalLapor: DateTime(2026, 11, 20, 9, 0),
    status: status,
    pendukungIds: pendukungIds,
  );
}

void main() {
  group('Model & Provider Anti-Duplikasi / Upvote', () {
    test('Laporan menghitung jumlahDukungan, totalTerdampak, dan serialisasi', () {
      final l = _buatLaporan('R-1', pendukungIds: ['user-2', 'user-3']);
      expect(l.jumlahDukungan, 2);
      expect(l.totalTerdampak, 3);
      expect(l.sudahDidukungOleh('user-1'), isTrue);
      expect(l.sudahDidukungOleh('user-2'), isTrue);
      expect(l.sudahDidukungOleh('user-9'), isFalse);

      final map = l.toFirestore();
      expect(map['pendukungIds'], ['user-2', 'user-3']);

      final parsed = Laporan.fromFirestore('R-1', map);
      expect(parsed.pendukungIds, ['user-2', 'user-3']);
    });

    test('toggleDukungan menambah/membatalkan dukungan dan menolak pelapor asli/non-aktif', () async {
      final provider = LaporanProvider();
      final aktif = _buatLaporan('R-1');
      final selesai = _buatLaporan('R-2', status: StatusLaporan.selesai);
      await provider.tambahLaporan(aktif);
      await provider.tambahLaporan(selesai);

      // Pelapor asli tidak bisa upvote laporannya sendiri
      expect(await provider.toggleDukungan('R-1', uid: 'user-1'), isFalse);

      // Laporan selesai tidak bisa di-upvote
      expect(await provider.toggleDukungan('R-2', uid: 'user-2'), isFalse);

      // Pelapor lain bisa upvote lalu toggle batal
      expect(await provider.toggleDukungan('R-1', uid: 'user-2'), isTrue);
      expect(aktif.pendukungIds, ['user-2']);

      expect(await provider.toggleDukungan('R-1', uid: 'user-2'), isTrue);
      expect(aktif.pendukungIds, isEmpty);
    });

    test('cariPotensiDuplikat mendeteksi kode aset yang sama dan lokasi+kategori serupa', () async {
      final provider = LaporanProvider();
      await provider.tambahLaporan(
        _buatLaporan(
          'R-1',
          judul: 'Proyektor Ruang 301 Mati',
          lokasi: 'Gedung 2 Ruang 301',
          kodeAset: 'AST-2-3-PROYEKTOR-01',
        ),
      );
      await provider.tambahLaporan(
        _buatLaporan(
          'R-2',
          judul: 'AC Ruang 204 Bocor',
          lokasi: 'Gedung 1 Ruang 204',
          status: StatusLaporan.selesai,
        ),
      );

      // Cocok kode aset persis
      final viaKode = provider.cariPotensiDuplikat(
        judul: 'Alat bermasalah',
        lokasi: 'Tempat lain',
        kategori: KategoriKerusakan.listrik,
        kodeAset: 'ast-2-3-proyektor-01',
      );
      expect(viaKode.map((e) => e.id), ['R-1']);

      // Cocok kategori + lokasi
      final viaLokasi = provider.cariPotensiDuplikat(
        judul: 'Layar proyektor mati',
        lokasi: 'Gedung 2 Ruang 301',
        kategori: KategoriKerusakan.fasilitas,
      );
      expect(viaLokasi.map((e) => e.id), ['R-1']);

      // Laporan yang sudah selesai tidak muncul sebagai duplikat
      final selesaiTidakMuncul = provider.cariPotensiDuplikat(
        judul: 'AC Ruang 204 Bocor',
        lokasi: 'Gedung 1 Ruang 204',
        kategori: KategoriKerusakan.fasilitas,
      );
      expect(selesaiTidakMuncul, isEmpty);
    });

    test('FilterLaporan mengurutkan berdasarkan dukungan terbanyak', () {
      final list = [
        _buatLaporan('R-1', pendukungIds: ['u2']),
        _buatLaporan('R-2', pendukungIds: ['u2', 'u3', 'u4']),
        _buatLaporan('R-3', pendukungIds: []),
      ];
      final urut = const FilterLaporan(
        urutan: UrutanLaporan.dukungan,
      ).terapkan(list, '');
      expect(urut.map((e) => e.id), ['R-2', 'R-1', 'R-3']);
    });
  });

  group('UI Anti-Duplikasi & Upvote', () {
    testWidgets('BuatLaporanPage menampilkan peringatan duplikat dan tombol dukung', (tester) async {
      final provider = LaporanProvider();
      final laporan = _buatLaporan('R-1');
      await provider.tambahLaporan(laporan);

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => BuatLaporanPage(
                      provider: provider,
                      user: _pelapor2,
                    ),
                  ),
                ),
                child: const Text('Buka Form'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Buka Form'));
      await tester.pumpAndSettle();

      final fieldJudul = find.byType(TextFormField).at(0);
      await tester.ensureVisible(fieldJudul);
      await tester.pumpAndSettle();
      await tester.enterText(fieldJudul, 'Proyektor Ruang 301 Mati');

      final fieldLokasi = find.byType(TextFormField).at(1);
      await tester.ensureVisible(fieldLokasi);
      await tester.pumpAndSettle();
      await tester.enterText(fieldLokasi, 'Gedung 2 Ruang 301');
      await tester.pumpAndSettle();

      expect(find.text('Laporan Serupa Sudah Ada (1)'), findsOneWidget);
      final tombolDukung = find.text('Saya Mengalami Ini Juga (+1)');
      expect(tombolDukung, findsOneWidget);

      await tester.ensureVisible(tombolDukung);
      await tester.pumpAndSettle();
      await tester.tap(tombolDukung);
      await tester.pumpAndSettle();

      expect(laporan.pendukungIds, ['user-2']);
      expect(find.text('Buka Form'), findsOneWidget);
    });

    testWidgets('DetailLaporanPage memungkinkan pelapor lain menekan tombol Saya Mengalami Hal yang Sama', (tester) async {
      final provider = LaporanProvider();
      final laporan = _buatLaporan('R-1');
      await provider.tambahLaporan(laporan);

      await tester.pumpWidget(
        MaterialApp(
          home: DetailLaporanPage(
            laporan: laporan,
            provider: provider,
            user: _pelapor2,
          ),
        ),
      );

      final tombolSama = find.text('Saya Mengalami Hal yang Sama (0)');
      expect(tombolSama, findsOneWidget);

      await tester.ensureVisible(tombolSama);
      await tester.pumpAndSettle();
      await tester.tap(tombolSama);
      await tester.pumpAndSettle();

      expect(laporan.pendukungIds, ['user-2']);
      expect(find.text('Sudah Didukung (1)'), findsOneWidget);
      expect(find.text('2 orang (1 dukungan)'), findsOneWidget);
    });
  });
}
