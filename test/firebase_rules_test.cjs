// Jalankan hanya melalui Firebase Emulator Suite, tanpa akses proyek asli.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const project = 'demo-pengaduan-kampus';
const host = process.env.FIRESTORE_EMULATOR_HOST;
const root = `projects/${project}/databases/(default)/documents`;
const url = `http://${host}/v1/${root}`;
function token(uid, emailVerified = true, email = `${uid}@example.com`) {
  const encode = x => Buffer.from(JSON.stringify(x)).toString('base64url');
  return `${encode({ alg: 'none', typ: 'JWT' })}.${encode({
    sub: uid, user_id: uid, aud: project, iss: `https://securetoken.google.com/${project}`,
    iat: Math.floor(Date.now() / 1000), exp: Math.floor(Date.now() / 1000) + 3600,
    email_verified: emailVerified, email,
    firebase: { sign_in_provider: 'password' },
  })}.`;
}
function value(v) {
  if (v === null) return { nullValue: null };
  if (typeof v === 'string') return { stringValue: v };
  if (typeof v === 'number') return { integerValue: String(v) };
  if (typeof v === 'boolean') return { booleanValue: v };
  if (v instanceof Date) return { timestampValue: v.toISOString() };
  if (Array.isArray(v)) return { arrayValue: { values: v.map(value) } };
  return { mapValue: { fields: fields(v) } };
}
function fields(obj) { return Object.fromEntries(Object.entries(obj).map(([k, v]) => [k, value(v)])); }
function headers(uid, emailVerified = true, email) {
  return { 'Content-Type': 'application/json', ...(uid ? { Authorization: `Bearer ${uid === 'owner' ? 'owner' : token(uid, emailVerified, email)}` } : {}) };
}
async function write(path, obj, uid, transforms = [], emailVerified = true, email) {
  return fetch(`${url}:commit`, { method: 'POST', headers: headers(uid, emailVerified, email),
    body: JSON.stringify({ writes: [{ update: { name: `${root}/${path}`, fields: fields(obj) },
      ...(transforms.length ? { updateTransforms: transforms.map(fieldPath => ({ fieldPath, setToServerValue: 'REQUEST_TIME' })) } : {}),
    }] }),
  });
}
async function writeBatch(writes, uid) {
  return fetch(`${url}:commit`, { method: 'POST', headers: headers(uid),
    body: JSON.stringify({ writes: writes.map(({ path, data, transforms = [] }) => ({
      update: { name: `${root}/${path}`, fields: fields(data) },
      ...(transforms.length ? {
        updateTransforms: transforms.map(fieldPath => ({
          fieldPath, setToServerValue: 'REQUEST_TIME',
        })),
      } : {}),
    })) }),
  });
}
async function status(response, expected) {
  const body = await response.text();
  assert.equal(response.status, expected, body);
}
function entry(status, uid, catatan = null) {
  return { status, waktu: new Date(), oleh: uid, olehId: uid, catatan };
}
function laporan(id, uid = 'pelapor') {
  return { judul: `Laporan ${id}`, deskripsi: 'Lampu mati', lokasi: 'Gedung A',
    kategori: 'listrik', prioritas: 'sedang', pelapor: uid, pelaporId: uid,
    tanggalLapor: new Date(), status: 'menunggu', catatanAdmin: null,
    teknisiId: null, teknisiNama: null, fotoPaths: [], fotoSesudahPaths: [],
    revisi: 0, riwayat: [entry('menunggu', uid)], updatedBy: uid };
}
async function perubahan(d, id, uid, berikut, extra = {}) {
  Object.assign(d, extra, { status: berikut, revisi: d.revisi + 1, updatedBy: uid });
  d.riwayat.push(entry(berikut, uid));
  return write(`laporan/${id}`, d, uid, ['updatedAt']);
}
test('aturan akses dan alur laporan di emulator', { skip: !host }, async t => {
  for (const [uid, role] of [['admin', 'admin'], ['teknisi', 'teknisi'], ['lain', 'mahasiswa'], ['pelapor', 'mahasiswa']]) {
    await status(await write(`users/${uid}`, { uid, role, name: uid }, 'owner'), 200);
  }
  await status(await write('users/belum-terverifikasi', {
    uid: 'belum-terverifikasi', role: 'mahasiswa', name: 'Belum terverifikasi',
  }, 'owner'), 200);
  await t.test('profil privat dan peningkatan peran ditolak', async () => {
    await status(await fetch(`${url}/users/pelapor`), 403);
    await status(await fetch(`${url}/users/pelapor`, { headers: headers('lain') }), 403);
    await status(await fetch(`${url}/users/belum-terverifikasi`, {
      headers: headers('belum-terverifikasi', false),
    }), 403);
    await status(await write('users/baru-belum-terverifikasi', {
      uid: 'baru-belum-terverifikasi',
      name: 'Baru',
      nim: '241402101',
      email: 'baru@example.com',
      phone: '081234567890',
      role: 'mahasiswa',
    }, 'baru-belum-terverifikasi', ['createdAt'], false), 200);
    await status(await fetch(`${url}/users/baru-belum-terverifikasi`, {
      headers: headers('baru-belum-terverifikasi', false),
    }), 403);
    await status(await write('users/pelapor', { uid: 'pelapor', role: 'admin', name: 'pelapor' }, 'pelapor'), 403);
  });
  const d = laporan('utama');
  const path = 'laporan/pelapor/utama/sebelum/pelapor/foto';
  await t.test('referensi foto lokal harus milik laporan yang benar', async () => {
    const palsu = laporan('foto-palsu');
    palsu.fotoPaths = ['laporan/lain/lain/sebelum/lain/foto'];
    await status(await write('laporan/foto-palsu', palsu, 'pelapor', ['createdAt', 'updatedAt']), 403);
    d.fotoPaths.push(path);
  });
  await t.test('pelapor boleh menyimpan foto sebelum laporan dibuat', async () => {
    await status(await write('laporan/utama/foto/foto', {
      data: 'YWJj',
      mime: 'image/jpeg',
      jenis: 'sebelum',
      pemilikId: 'pelapor',
      uploaderId: 'pelapor',
      ukuran: 3,
    }, 'pelapor', ['createdAt']), 200);
  });
  await t.test('pelapor membuat laporan, pengguna lain tidak dapat membaca', async () => {
    const ringkasan = {
      judul: d.judul,
      deskripsi: d.deskripsi,
      lokasi: d.lokasi,
      kategori: d.kategori,
      prioritas: d.prioritas,
      pelapor: d.pelapor,
      pelaporId: d.pelaporId,
      tanggalLapor: d.tanggalLapor,
      status: d.status,
      pendukungIds: [],
    };
    await status(await writeBatch([
      { path: 'laporan/utama', data: d, transforms: ['createdAt', 'updatedAt'] },
      { path: 'laporan_kampus/utama', data: ringkasan, transforms: ['updatedAt'] },
    ], 'pelapor'), 200);
    await status(await fetch(`${url}/laporan/utama`, { headers: headers('lain') }), 403);
    await status(await fetch(`${url}/laporan/utama`, { headers: headers('pelapor') }), 200);
    const snap = await (await fetch(`${url}/laporan/utama`, { headers: headers('owner') })).json();
    d.createdAt = new Date(snap.fields.createdAt.timestampValue);
  });
  await t.test('kueri harus sesuai pemilik atau peran admin', async () => {
    const query = uid => fetch(`${url}:runQuery`, { method: 'POST', headers: headers(uid),
      body: JSON.stringify({ structuredQuery: { from: [{ collectionId: 'laporan' }] } }),
    });
    await status(await query('pelapor'), 403);
    await status(await query('admin'), 200);
    await status(await fetch(`${url}:runQuery`, { method: 'POST', headers: headers('pelapor'),
      body: JSON.stringify({ structuredQuery: { from: [{ collectionId: 'laporan' }],
        where: { fieldFilter: { field: { fieldPath: 'pelaporId' }, op: 'EQUAL', value: value('pelapor') } },
      } }),
    }), 200);
  });
  await t.test('pelapor tidak boleh verifikasi atau memalsukan pemilik', async () => {
    const palsu = structuredClone(d);
    await status(await perubahan(palsu, 'utama', 'pelapor', 'diverifikasi'), 403);
    await status(await write('laporan/palsu', laporan('palsu', 'lain'), 'pelapor', ['createdAt', 'updatedAt']), 403);
  });
  await t.test('admin verifikasi dan penugasan; teknisi hanya tugasnya', async () => {
    await status(await perubahan(d, 'utama', 'admin', 'diverifikasi'), 200);
    await status(await perubahan(d, 'utama', 'admin', 'ditugaskan', { teknisiId: 'teknisi', teknisiNama: 'Teknisi' }), 200);
    await status(await fetch(`${url}/laporan/utama`, { headers: headers('teknisi') }), 200);
    const palsu = structuredClone(d);
    await status(await perubahan(palsu, 'utama', 'lain', 'diproses'), 403);
    await status(await perubahan(d, 'utama', 'teknisi', 'diproses'), 200);
  });
  await t.test('foto sesudah dan penyelesaian tersimpan; audit lama tidak boleh diubah', async () => {
    const after = 'laporan/pelapor/utama/sesudah/teknisi/foto';
    const palsu = structuredClone(d);
    palsu.riwayat[0].catatan = 'Riwayat dipalsukan';
    await status(await perubahan(palsu, 'utama', 'teknisi', 'selesai'), 403);
    await status(await perubahan(d, 'utama', 'teknisi', 'selesai', { fotoSesudahPaths: [after] }), 200);
  });
  await t.test('laporan final tidak boleh diubah atau ditimpa revisi lama', async () => {
    const palsu = structuredClone(d);
    await status(await perubahan(palsu, 'utama', 'admin', 'menunggu'), 403);
    await status(await write('laporan/utama', d, 'teknisi', ['updatedAt']), 403);
  });
  await t.test('draf dan status baca privat per akun', async () => {
    const draft = { laporanId: 'draf-baru', judul: '', deskripsi: '', lokasi: '', kategori: 'fasilitas', prioritas: 'sedang', fotoPaths: [] };
    await status(await write('users/pelapor/draf/aktif', draft, 'pelapor', ['updatedAt']), 200);
    await status(await fetch(url + '/users/pelapor/draf/aktif', { headers: headers('lain') }), 403);
    await status(await write('users/pelapor/draf/aktif', draft, 'lain', ['updatedAt']), 403);
    await status(await write('users/pelapor/dibaca/utama_1', {}, 'pelapor', ['waktu']), 200);
    await status(await write('users/pelapor/dibaca/utama_1', {}, 'lain', ['waktu']), 403);
  });
  await t.test('lokasi hanya dapat ditambah admin, klarifikasi hanya peserta', async () => {
    await status(await write('lokasi/a', { nama: 'Gedung A' }, 'admin', ['createdAt']), 200);
    await status(await write('lokasi/b', { nama: 'Gedung B' }, 'pelapor', ['createdAt']), 403);
    await status(await write('laporan/utama/komentar/c1', { uid: 'pelapor', nama: 'Pelapor', teks: 'Terima kasih' }, 'pelapor', ['createdAt']), 200);
    await status(await write('laporan/utama/komentar/c2', { uid: 'lain', nama: 'Lain', teks: 'Tidak boleh' }, 'lain', ['createdAt']), 403);
    await status(await fetch(url + '/laporan/utama/komentar/c1', { headers: headers('lain') }), 403);
    await status(await write('users/pelapor/devices/t', { token: 'contoh' }, 'lain', ['updatedAt']), 403);
    await status(await write('users/pelapor/devices/t', { token: 'contoh' }, 'pelapor', ['updatedAt']), 200);
  });
  await t.test('hanya pemilik boleh membuka ulang dan mengonfirmasi hasil', async () => {
    const palsu = structuredClone(d);
    await status(await perubahan(palsu, 'utama', 'lain', 'diproses', { catatanAdmin: 'Masih rusak' }), 403);
    await status(await perubahan(d, 'utama', 'pelapor', 'diproses', { catatanAdmin: 'Masih rusak', dikonfirmasi: false }), 200);
    await status(await perubahan(d, 'utama', 'teknisi', 'selesai'), 200);
    const teknisiPalsu = structuredClone(d);
    await status(await perubahan(teknisiPalsu, 'utama', 'teknisi', 'selesai', { dikonfirmasi: true }), 403);
    await status(await perubahan(d, 'utama', 'pelapor', 'selesai', { dikonfirmasi: true }), 200);
    const ulang = structuredClone(d);
    await status(await perubahan(ulang, 'utama', 'pelapor', 'diproses', { dikonfirmasi: false, catatanAdmin: 'Ulang' }), 403);
  });

});
