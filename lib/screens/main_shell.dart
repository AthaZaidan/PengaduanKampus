import 'package:cloud_firestore/cloud_firestore.dart';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../models/app_user.dart';
import '../providers/laporan_provider.dart';
import '../widgets/status_sinkronisasi.dart';
import 'admin/admin_shell.dart';
import 'teknisi/teknisi_shell.dart';
import 'user/user_shell.dart';

/// Pintu masuk setelah login: membaca peran pengguna dari Firestore lalu
/// mengarahkan ke shell yang sesuai:
///  - admin fasilitas -> `screens/admin/`
///  - teknisi         -> `screens/teknisi/`
///  - pelapor         -> `screens/user/` (mahasiswa, dosen, staf)
class MainShell extends StatefulWidget {
  final LaporanProvider provider;
  const MainShell({super.key, required this.provider});

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  String? _streamUid;
  Stream<DocumentSnapshot<Map<String, dynamic>>>? _profilStream;
  String? _uidTerhubung;
  PeranPengguna? _peranTerhubung;

  Stream<DocumentSnapshot<Map<String, dynamic>>> _buatStream(String uid) =>
      FirebaseFirestore.instance.collection('users').doc(uid).snapshots();

  @override
  void dispose() {
    widget.provider.putuskan();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final auth = FirebaseAuth.instance.currentUser;
    if (auth == null) {
      return const Scaffold(
        body: Center(child: Text('Sesi berakhir. Silakan masuk lagi.')),
      );
    }
    if (_streamUid != auth.uid) {
      _streamUid = auth.uid;
      _profilStream = _buatStream(auth.uid);
      _uidTerhubung = null;
      _peranTerhubung = null;
    }

    return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: _profilStream,
      builder: (context, snap) {
        if (snap.hasError) {
          return Scaffold(
            appBar: AppBar(title: const Text('Profil belum termuat')),
            body: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Padding(
                    padding: EdgeInsets.all(24),
                    child: Text(
                      'Profil gagal dimuat. Periksa koneksi internet Anda.',
                      textAlign: TextAlign.center,
                    ),
                  ),
                  FilledButton(
                    onPressed: () => setState(() {
                      _profilStream = _buatStream(auth.uid);
                    }),
                    child: const Text('Coba lagi'),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    snap.error.toString(),
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            ),
          );
        }
        if (snap.connectionState != ConnectionState.done) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }
        final dokumen = snap.data;
        if (dokumen == null || !dokumen.exists) {
          return const Scaffold(
            body: Center(
              child: Text('Profil belum tersedia. Hubungi admin kampus.'),
            ),
          );
        }

        final aktif = AppUser.dariData(
          uid: auth.uid,
          data: dokumen.data()!,
          namaAuth: auth.displayName,
          emailAuth: auth.email,
        );
        if (_uidTerhubung != aktif.uid || _peranTerhubung != aktif.peran) {
          widget.provider.hubungkan(aktif);
          _uidTerhubung = aktif.uid;
          _peranTerhubung = aktif.peran;
        }

        if (aktif.peran.isAdmin) {
          return _denganStatus(
            AdminShell(
              key: const ValueKey('admin'),
              provider: widget.provider,
              user: aktif,
            ),
          );
        }
        if (aktif.peran.isTeknisi) {
          return _denganStatus(
            TeknisiShell(
              key: const ValueKey('teknisi'),
              provider: widget.provider,
              user: aktif,
            ),
          );
        }
        return _denganStatus(
          UserShell(
            key: const ValueKey('pelapor'),
            provider: widget.provider,
            user: aktif,
          ),
        );
      },
    );
  }

  Widget _denganStatus(Widget halaman) => ColoredBox(
    color: Theme.of(context).colorScheme.surface,
    child: SafeArea(
      bottom: false,
      child: Column(
        children: [
          StatusSinkronisasi(provider: widget.provider),
          Expanded(child: halaman),
        ],
      ),
    ),
  );
}
