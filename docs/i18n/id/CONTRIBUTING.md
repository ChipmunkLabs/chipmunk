# Berkontribusi pada Chipmunk

<p align="center"><a href="README.md">README</a> · <a href="../../../CONTRIBUTING.md">English</a> · <a href="../../../CONTRIBUTING.ko.md">한국어</a> · <a href="../../../CONTRIBUTING.zh-CN.md">简体中文</a> · <a href="../zh-TW/CONTRIBUTING.md">繁體中文</a> · <a href="../es/CONTRIBUTING.md">Español</a> · <a href="../fr/CONTRIBUTING.md">Français</a> · <a href="../de/CONTRIBUTING.md">Deutsch</a> · <a href="../hi/CONTRIBUTING.md">हिन्दी</a> · <a href="../ar/CONTRIBUTING.md">العربية</a> · <a href="../bn/CONTRIBUTING.md">বাংলা</a> · <a href="../pt-BR/CONTRIBUTING.md">Português (Brasil)</a> · <strong>Bahasa Indonesia</strong> · <a href="../ur/CONTRIBUTING.md">اردو</a> · <a href="../ru/CONTRIBUTING.md">Русский</a> · <a href="../ja/CONTRIBUTING.md">日本語</a> · <a href="../pcm/CONTRIBUTING.md">Nigerian Pidgin</a> · <a href="../ar-EG/CONTRIBUTING.md">العربية (مصر)</a> · <a href="../README.md">Semua bahasa</a></p>

Terima kasih atas minat Anda pada Chipmunk — ruang kerja AI untuk macOS yang
mengutamakan pemrosesan lokal, dengan aplikasi pendamping iPhone yang masih
dikembangkan. Panduan ini menjelaskan cara menyiapkan build lokal, menjalankan
pemeriksaan proyek, dan mengembangkan gagasan hingga pull request digabung.

Chipmunk dikembangkan secara independen. Aplikasi macOS-nya tersedia sebagai
pratinjau publik untuk evaluasi pada proyek tepercaya, bukan rilis produksi
yang telah memenuhi seluruh persyaratan. Kode sumbernya masih aktif
dikembangkan. Utamakan perubahan kecil yang terverifikasi dengan baik,
alih-alih penulisan ulang berskala besar.

## Cara berkontribusi

- **Laporkan masalah yang dapat direproduksi** menggunakan
  [templat laporan bug](../../../.github/ISSUE_TEMPLATE/bug_report.md).
- **Usulkan fitur atau perbaikan** melalui issue yang menjelaskan motivasi,
  perilaku yang diharapkan, serta cara memverifikasinya.
- **Perbaiki dokumentasi** di `docs/`, [panduan pengguna](../../../docs/User-guide.md),
  atau [README](README.md).
- **Perbaiki atau implementasikan kode** di aplikasi native, inti bersama,
  aplikasi pendamping iPhone, atau prototipe Node/web yang dipertahankan.

Sebelum memulai pekerjaan berskala besar, periksa issue yang sudah ada agar
tidak terjadi duplikasi. Lihat pula [cakupan saat ini dan tahapan kualifikasi
yang tersisa](../../../docs/Mac-roadmap-status.md) serta
[catatan kemajuan dan verifikasi](../../../V1_PROGRESS.md) agar perubahan Anda
sejalan dengan peta jalan terkini, bukan bagian yang sudah beralih.

## Prasyarat

Lingkungan pengembangan yang telah diuji untuk aplikasi macOS:

- **Mac dengan Apple silicon** dan **Xcode lengkap yang telah dipilih**.
  Toolchain Swift, simulator, dan `xcodebuild` berasal dari Xcode, bukan hanya
  Command Line Tools.
- **macOS 13.0** sebagai target deployment minimum aplikasi. Fitur tertentu
  memerlukan versi OS, perangkat keras, atau koneksi yang lebih tinggi.
  Contohnya, Apple Intelligence memerlukan Mac yang memenuhi syarat dengan
  macOS 26 atau lebih baru.
- **Node.js 20 atau lebih baru** untuk menjalankan atau menguji prototipe
  Node/web asli.
- **Python 3** hanya diperlukan untuk alat bantu opsional, seperti pengunduhan
  runtime isolated-Python dan skrip manifest input build.

Build aplikasi Windows dan Linux belum termasuk dalam lingkungan yang
terverifikasi saat ini. Inti bersama (lihat [Arsitektur](#gambaran-umum-arsitektur))
disusun agar inti C++ atau Rust yang digunakan bersama kelak dapat mendampingi
atau menggantikan inti Swift saat ini tanpa mengubah UI.

## Persiapan lokal

Klon repositori organisasi dan lakukan build dari direktori akar repositori:

```bash
git clone https://github.com/ChipmunkLabs/chipmunk.git
cd chipmunk
swift build
```

Kemudian jalankan aplikasinya:

```bash
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

Profil baru yang memenuhi syarat akan otomatis memilih model gratis dari Apple
yang berjalan langsung di perangkat jika tersedia, tanpa server, kunci API,
akun, atau pengalihan ke cloud. Mulailah dengan pustaka data sementara agar
pustaka data asli tidak digunakan (hentikan dahulu semua proses Chipmunk
yang sedang berjalan):

```bash
open -n .build/out/Chipmunk.app --args --temporary-library
```

Mode sementara memisahkan data aplikasi, tetapi bukan sandbox OS.

## Perintah build, jalankan, dan uji

Jalankan semua perintah berikut dari direktori akar repositori.

### Aplikasi macOS native

```bash
# Compile the Swift package and run the unit tests. Skipping the design
# comparison fixtures matches the documented commands in the user guide
# and release guide.
swift build
swift test --skip ZZDesignCompareTests

# The local qualification pass used before release work.
# Add --help for opt-in native layout and toolchain fixtures.
bash Tools/qualify-local.sh

# Build the .app bundle with ad-hoc signing and open it.
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

Beberapa kasus streaming di `ChatViewModelOrchestrationTests` sensitif
terhadap waktu eksekusi. Saat panduan ini diverifikasi, kasus tersebut gagal
dengan pesan "time out waiting" pada pengujian paralel bawaan, meskipun seluruh
58 kasus dari rangkaian pengujian yang sama lulus dengan
`swift test --no-parallel --filter ChatViewModelOrchestrationTests`.
Jika sejumlah kasus dalam rangkaian itu gagal karena timeout, jalankan ulang
secara berurutan sebelum menganggapnya sebagai regresi.

Kandidat rilis yang telah dioptimalkan memerlukan langkah tambahan yang
bersifat opsional: mengunduh runtime Python dengan versi tetap
(`python3 Tools/IsolatedRunner/prepare-runtime.py
--fetch`), melakukan build dengan `make-app.sh release --candidate`, serta
menjalankan pemeriksaan `Tools/verify-candidate.sh`. Langkah ini bergantung
pada platform dan toolchain. Urutan lengkap tercantum dalam
[panduan mulai cepat README](README.md#mulai-cepat) dan
[panduan rilis Mac](../../../docs/Mac-release.md).

### Pendamping iPhone (opsional)

Aplikasi pendamping adalah proyek Xcode terpisah. Kompilasikan tanpa tanda
tangan digital dan jalankan pengujian simulatornya:

```bash
xcodebuild -project Phone/Chipmunk.xcodeproj \
  -scheme ChipmunkPhone -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO build

# Substitute an installed simulator's device name and OS if necessary.
xcodebuild -project Phone/Chipmunk.xcodeproj \
  -scheme ChipmunkPhone -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -parallel-testing-enabled NO test
```

Lihat [Phone/README.md](../../../Phone/README.md) untuk detail. Pemasangan
pada perangkat fisik, penandatanganan digital, dan pemasangan koneksi dengan
perangkat asli tetap memerlukan persetujuan pemilik secara terpisah.

### Prototipe Node/web (opsional)

Prototipe asli diarsipkan di `Legacy/prototype/` dan tetap diuji dari sana:

```bash
cd Legacy/prototype
npm start   # runs the loopback host (node src/host.js)
npm test    # runs node --test tests/
```

Catatan pengujian prototipe tersedia dalam
[panduan pengguna](../../../docs/User-guide.md#original-nodeweb-prototype).

### Continuous integration

Repositori ini tidak menggunakan CI berbayar. Verifikasi dijalankan secara
lokal, dan alur kerja yang menimbulkan biaya runner milik GitHub dihindari.
Jalankan pemeriksaan yang relevan di perangkat Anda dan laporkan hasilnya.

## Gambaran umum arsitektur

- **`Sources/ChipmunkCore/`** — logika yang tidak bergantung pada platform:
  model, katalog model lokal, penyimpanan sesi, dan kontrak inferensi. Saat
  ini berbentuk target pustaka SwiftUI; dirancang agar inti bersama (C++ atau
  Rust, belum diputuskan) dapat mendampingi atau menggantikannya tanpa
  mengubah UI.
- **`Sources/ChipmunkApp/`** — hanya antarmuka SwiftUI untuk macOS beserta
  sumber daya aplikasi.
- **`tests/ChipmunkCoreTests/`** dan **`tests/ChipmunkAppTests/`** — pengujian
  unit logika inti dan orkestrasi view-model melalui `ChatViewModel`,
  `SessionStoring`, dan `OMLXClient` yang sebenarnya.
- **`Phone/`** — proyek Xcode aplikasi pendamping iPhone dengan kontraknya
  sendiri dan pengujian visual berbasis fixture di bawah `Phone/Tests/`.
- **`Legacy/prototype/`** (`src/`, `public/`, `tests/*.test.js`, `package.json`) —
  prototipe Node/web Stage-0 asli yang sengaja diarsipkan. Berkas dan
  perilakunya menjadi acuan migrasi; jangan hapus atau ganti tanpa
  mendiskusikan rencananya.
- **`Tools/`** — skrip build, penandatanganan, kualifikasi, dan verifikasi
  (shell dan Python), termasuk `make-app.sh`, `qualify-local.sh`, dan
  `verify-candidate.sh`.
- **`docs/`** — panduan dan catatan: [panduan pengguna](../../../docs/User-guide.md),
  [rilis dan rollback](../../../docs/Mac-release.md),
  [status peta jalan](../../../docs/Mac-roadmap-status.md),
  [Python terisolasi](../../../docs/Isolated-Python.md), dan lainnya.
- **`.github/ISSUE_TEMPLATE/`** — [templat laporan bug](../../../.github/ISSUE_TEMPLATE/bug_report.md).

Paket ini dibangun dengan Swift Package Manager, bukan `.xcodeproj` buatan
tangan, agar aplikasi dapat dibangun tanpa antarmuka grafis melalui
`swift build` dan `swift test`.

## Konvensi penulisan kode

- **Buat perubahan kecil yang mudah ditinjau.** Satu perubahan bermakna per
  pull request, dengan input dan kriteria penerimaan yang jelas. Buat commit
  secara berkala di branch fitur, alih-alih membuat satu commit besar.
- **Pisahkan UI platform dari logika bersama.** Logika baru yang tidak
  bergantung pada SwiftUI ditempatkan di `ChipmunkCore`; biarkan
  `ChipmunkApp` berfokus pada antarmuka.
- **Ikuti gaya kode di sekitarnya.** Berkas Swift mengikuti penamaan dan
  pengaturan area masing-masing; prototipe Node mempertahankan gaya modul
  ECMAScript sederhana. Tulis pesan commit sebagai ringkasan singkat dengan
  kata kerja aktif, misalnya "Fix workspace navigation" atau
  "Add the Chip local chat prototype".
- **Tambahkan atau perbarui pengujian saat perilaku berubah.** Pengujian inti
  dan view-model ada di `tests/`; aplikasi pendamping memiliki pengujian
  tersendiri di `Phone/Tests/`. Jika memungkinkan, uji melalui alur kerja
  pengguna yang normal.
- **Jangan simpan data di repositori.** Jangan pernah memasukkan transkrip sesi,
  data percakapan pribadi, rahasia, berkas model, atau cadangan pustaka data
  ke dalam commit. Direktori runtime `/data/`, `.build/`, dan `node_modules/`
  diabaikan oleh Git.
- **Bersihkan data sensitif dari bukti.** Hapus nama, jalur berkas, alamat email,
  informasi akun, kredensial, kode pemasangan perangkat, serta rincian
  repositori privat dari issue dan komentar. Gunakan teks rekaan dan proyek
  sementara jika memungkinkan.
- **Laporkan hasil dengan jujur.** Jangan mengklaim bahwa pengujian, build,
  atau verifikasi lulus kecuali sudah dijalankan dan benar-benar lulus.
  Sebutkan pemeriksaan yang dijalankan serta yang belum terverifikasi.

## Alur kerja branch dan pull request

Semua perubahan masuk ke `main` melalui pull request. Aturan repositori
**Protect Main** mewajibkan PR untuk setiap perubahan pada branch default,
sekaligus memblokir penghapusan branch dan force push di sana.

1. **Buka atau temukan issue.** Gunakan
   [templat laporan bug](../../../.github/ISSUE_TEMPLATE/bug_report.md) untuk
   laporan bug. Usulan fitur dapat berupa issue biasa yang menjelaskan
   motivasi, perilaku yang diharapkan, serta cara verifikasinya.
2. **Buat branch bernama jelas** dari `main`, misalnya `local-chat`,
   `session-menu`, atau `fix-streaming`. Jangan pernah bekerja langsung di
   `main`.
3. **Buat commit kecil yang bermakna**, periksa setiap diff yang telah masuk
   staging, dan jalankan pemeriksaan lokal yang relevan (`swift test`,
   `npm test`, atau skrip alat bantu yang Anda ubah).
4. **Buka pull request** ke `main` yang menjelaskan perubahan, verifikasi yang
   dijalankan, serta batasan yang masih ada. Rujuk issue dengan kata kunci
   seperti `Fixes #123` jika PR sepenuhnya menyelesaikannya. Issue baru ditutup
   ketika referensi tersebut masuk ke branch default.
5. **Peninjauan.** Pemilik meninjau dan menggabungkan PR ke `main`. Push
   berikutnya ke branch yang telah disetujui merupakan proses rutin;
   force push memerlukan persetujuan eksplisit. Tanggapi masukan peninjauan
   dalam utas yang relevan.

## Laporan keamanan dan privasi

Chipmunk menyimpan data pribadi secara lokal. Kredensial, transkrip, dan kode
pemasangan perangkat tidak boleh masuk ke issue publik, commit, atau fixture
pengujian. Jika menemukan potensi masalah keamanan atau privasi, hubungi
pemilik melalui jalur privat (seperti disarankan dalam
[templat laporan bug](../../../.github/ISSUE_TEMPLATE/bug_report.md)),
bukan dengan membuka issue publik yang memuat detail masalah tersebut.

## Kontribusi AI

Alat AI dapat membantu pengembangan. Jika Anda berkontribusi dengan bantuan
asisten AI:

- **Verifikasi semua klaim asisten.** Jalankan build, pengujian, dan alur
  kerja pengguna; laporkan hasil sebenarnya dalam deskripsi PR.
- **Pastikan perubahan mudah ditinjau.** Minta bagian kecil dengan input dan
  kriteria penerimaan yang jelas, alih-alih satu hasil generasi berskala besar.
- **Atribusi.** Kontribusi AI diakui melalui kredit rekan penulis hanya jika
  diminta secara eksplisit oleh maintainer; kontributor tidak perlu
  menambahkan kredit rekan penulis secara bawaan. Lihat bagian
  [Atribusi pengembangan](README.md#atribusi-pengembangan) di README untuk
  pernyataan selengkapnya.

## Lisensi

Dengan berkontribusi, Anda menyetujui bahwa kontribusi Anda akan dilisensikan
dengan [Lisensi MIT](../../../LICENSE), sama seperti lisensi proyek ini.

## Langkah berikutnya

- [README](README.md) — fitur, panduan mulai cepat, pilihan model, dan privasi.
- [Panduan pengguna](../../../docs/User-guide.md) — penggunaan sehari-hari,
  termasuk prototipe asli.
- [Status peta jalan Mac](../../../docs/Mac-roadmap-status.md) — cakupan
  saat ini dan tahapan kualifikasi yang tersisa.
- [V1_PROGRESS.md](../../../V1_PROGRESS.md) — catatan pengembangan dan verifikasi.
- [Catatan rilis](../../../docs/Release-notes-1.0.0.md) — cakupan pratinjau 1.0.0.

<sub>Diterjemahkan dari commit sumber berbahasa Inggris <a href="https://github.com/ChipmunkLabs/chipmunk/commit/5d27b54">5d27b54</a>; dokumen berbahasa Inggris yang menjadi acuan resmi.</sub>
