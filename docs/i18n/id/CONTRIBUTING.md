<p align="center"><a href="README.md">README</a> · <a href="../../../README.md">English</a> · <a href="../README.md">Indeks</a></p>

# Berkontribusi pada Chipmunk

Terima kasih atas minat Anda pada Chipmunk — ruang kerja AI yang
mengutamakan local untuk macOS, dengan pendamping iPhone yang masih
dikembangkan. Panduan ini menjelaskan cara menyiapkan build lokal, menjalankan
check milik proyek, dan membawa satu perubahan dari ide menjadi pull request
yang sudah termerge.

Chipmunk dikembangkan secara independen dan app macOS-nya tersedia sebagai
public preview untuk evaluasi proyek tepercaya, bukan rilis produksi yang
sudah terkualifikasi. Kontributor baru sebaiknya mengharapkan codebase yang
masih berevolusi aktif dan lebih menghargai perubahan kecil yang terverifikasi
dengan baik daripada rewrite besar.

## Cara berkontribusi

- **Laporkan masalah yang reproducible** menggunakan
  [template bug report](../../../.github/ISSUE_TEMPLATE/bug_report.md).
- **Usulkan satu fitur atau perbaikan** dalam issue yang menjelaskan
  motivasinya, perilaku yang diharapkan, dan cara Anda akan memverifikasinya.
- **Perbaiki dokumentasi** di `docs/`, [panduan pengguna](../../../docs/User-guide.md),
  atau [README](../../../README.md).
- **Perbaiki atau implementasikan kode** di app native, shared core, pendamping
  iPhone, atau prototipe Node/web yang dipertahankan.

Sebelum memulai pekerjaan yang cukup besar, periksa issue yang sudah ada untuk
menghindari duplikat dan lihat [cakupan saat ini dan kualifikasi yang
tersisa](../../../docs/Mac-roadmap-status.md) serta
[rekaman progres dan verifikasi](../../../V1_PROGRESS.md) agar perubahan Anda
menyasar roadmap saat ini, bukan area yang sudah berpindah.

## Prasyarat

Development setup yang sudah teruji untuk app macOS adalah:

- Satu **Mac Apple silicon** dengan **full Xcode dipilih** (Swift toolchain,
  simulator, dan `xcodebuild` datang dari Xcode, bukan Command Line Tools
  semata).
- **macOS 13.0** sebagai target deployment minimum app. Fitur individual punya
  persyaratan OS, hardware, atau koneksi yang lebih tinggi — misalnya, Apple
  Intelligence memerlukan Mac yang memenuhi syarat pada macOS 26 atau lebih
  baru.
- **Node.js 20 atau lebih baru** untuk menjalankan atau menguji prototipe
  Node/web asli.
- **Python 3** hanya untuk tooling opsional, seperti pengambilan runtime
  isolated-Python dan script manifest build input.

Build aplikasi Windows dan Linux bukan bagian dari setup terverifikasi saat ini.
Shared core (lihat [Arsitektur](#gambaran-umum-arsitektur)) disusun agar core
C++ atau Rust bersama di kemudian hari bisa duduk di sampingnya atau
menggantikannya tanpa menyentuh UI.

## Persiapan lokal

Clone repositori organisasi dan build dari root repositori:

```bash
git clone https://github.com/ChipmunkLabs/chipmunk.git
cd chipmunk
swift build
```

Lalu jalankan app-nya:

```bash
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

Profil baru yang memenuhi syarat akan otomatis memilih model on-device gratis
dari Apple ketika tersedia, tanpa server, API key, akun, atau fallback ke
cloud. Untuk memulai dengan library sementara alih-alih library Anda yang
sebenarnya (quit semua proses Chipmunk yang sudah berjalan lebih dulu):

```bash
open -n .build/out/v1/Chipmunk.app --args --temporary-library
```

Temporary mode memisahkan data app; ini bukan OS sandbox.

## Perintah build, jalankan, dan uji

Semua perintah di bawah dijalankan dari root repositori.

### Aplikasi macOS native

```bash
# Compile paket Swift dan jalankan unit test. Melewatkan fixture perbandingan
# design sama dengan perintah terdokumentasi di panduan pengguna dan panduan
# rilis.
swift build
swift test --skip ZZDesignCompareTests

# Local qualification pass yang dipakai sebelum pekerjaan rilis.
# Tambahkan --help untuk fixture layout native dan toolchain yang opt-in.
bash Tools/qualify-local.sh

# Build bundle .app dengan ad-hoc signing lalu buka.
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

Beberapa kasus streaming di `ChatViewModelOrchestrationTests` sensitif
terhadap timing: dalam satu verification run untuk panduan ini, kasus-kasus itu
melaporkan kegagalan "time out waiting" di bawah eksekusi test paralel default,
sedangkan suite yang sama lulus seluruh 58 kasusnya dengan
`swift test --no-parallel --filter ChatViewModelOrchestrationTests`. Jika Anda
melihat gugus kegagalan timeout di suite itu, jalankan ulang secara serial
sebelum menganggapnya regression.

Kandidat rilis yang sudah dioptimasi melibatkan langkah opsional tambahan:
mengambil pinned Python runtime (`python3 Tools/IsolatedRunner/prepare-runtime.py
--fetch`), build dengan `make-app.sh release --candidate`, dan check
`Tools/verify-candidate.sh`. Langkah-langkah ini bergantung pada platform dan
toolchain; [quick start README](../../../README.md#quick-start) dan
[panduan rilis Mac](../../../docs/Mac-release.md) mendokumentasikan urutan
lengkapnya.

### Pendamping iPhone (opsional)

Pendamping ini adalah proyek Xcode terpisah. Compile tanpa signature dan
jalankan tes simulatornya:

```bash
xcodebuild -project Phone/Chipmunk.xcodeproj \
  -scheme ChipmunkPhone -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO build

# Ganti nama perangkat dan OS simulator terpasang bila diperlukan.
xcodebuild -project Phone/Chipmunk.xcodeproj \
  -scheme ChipmunkPhone -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -parallel-testing-enabled NO test
```

Lihat [Phone/README.md](../../../Phone/README.md) untuk detail. Instalasi
fisik, signing, dan pairing dengan perangkat asli tetap menjadi langkah
terpisah yang memerlukan persetujuan pemilik.

### Prototipe Node/web (opsional)

Prototipe aslinya dipertahankan dan masih diuji:

```bash
npm start   # menjalankan loopback host (node src/host.js)
npm test    # menjalankan node --test tests/
```

Catatan pengujian untuk prototipe ada di
[panduan pengguna](../../../docs/User-guide.md#original-nodeweb-prototype).

### Continuous integration

Tidak ada CI berbayar di repositori ini: verifikasi dijalankan secara lokal,
dan workflow yang akan menimbulkan biaya runner GitHub-hosted berbayar
dihindari. Jalankan check yang relevan di mesin Anda dan laporkan mana yang
lulus.

## Gambaran umum arsitektur

- **`Sources/ChipmunkCore/`** — logika yang independen platform: model, katalog
  model lokal, session store, dan kontrak inference. Saat ini berupa SwiftUI
  library target; dirancang agar shared core (C++ atau Rust, masih menjadi
  keputusan terbuka) bisa duduk di sampingnya atau menggantikannya tanpa
  menyentuh UI.
- **`Sources/ChipmunkApp/`** — antarmuka macOS SwiftUI saja, plus resource app.
- **`tests/ChipmunkCoreTests/`** dan **`tests/ChipmunkAppTests/`** — unit test
  untuk logika core dan orkestrasi view-model melalui `ChatViewModel`,
  `SessionStoring`, dan `OMLXClient` yang sebenarnya.
- **`Phone/`** — proyek Xcode pendamping iPhone dengan kontraknya sendiri dan
  tes visual fixture di bawah `Phone/Tests/`.
- **`src/`, `public/`, `tests/*.test.js`** — prototipe Node/web Stage-0 asli
  yang sengaja dipertahankan. File dan perilakunya menjadi acuan migrasi;
  jangan hapus atau gantikan tanpa mendiskusikan rencananya.
- **`Tools/`** — script build, signing, kualifikasi, dan verifikasi (shell dan
  Python), termasuk `make-app.sh`, `qualify-local.sh`, dan
  `verify-candidate.sh`.
- **`docs/`** — panduan dan rekaman: [panduan pengguna](../../../docs/User-guide.md),
  [rilis dan rollback](../../../docs/Mac-release.md),
  [status roadmap](../../../docs/Mac-roadmap-status.md),
  [isolated Python](../../../docs/Isolated-Python.md), dan lainnya.
- **`.github/ISSUE_TEMPLATE/`** — [template bug report](../../../.github/ISSUE_TEMPLATE/bug_report.md).

Paket ini di-build dengan Swift Package Manager (bukan `.xcodeproj` buatan
tangan) agar app bisa di-build secara headless dengan `swift build` dan
`swift test`.

## Konvensi coding

- **Perubahan kecil yang bisa direview.** Satu perubahan bermakna per pull
  request, dengan input dan acceptance criteria yang jelas. Commit sering-sering
  di branch fitur alih-alih menghasilkan satu commit besar.
- **Pisahkan UI platform dari logika yang dibagikan.** Logika baru yang tidak
  bergantung pada SwiftUI sebaiknya tempatnya di `ChipmunkCore`; biarkan
  `ChipmunkApp` fokus pada antarmuka.
- **Ikuti gaya di sekitarnya.** File Swift memakai penamaan dan organisasi yang
  sudah ada di area masing-masing; prototipe Node mempertahankan gaya modul
  ECMAScript yang sederhana. Pesan commit berupa ringkasan imperatif singkat,
  misalnya "Fix workspace navigation" atau "Add the Chip local chat prototype".
- **Tambahkan atau perbarui test bersama perubahan perilaku.** Test core dan
  view-model ada di bawah `tests/`; pendamping punya test sendiri di bawah
  `Phone/Tests/`. Uji melalui workflow pengguna normal ketika memungkinkan.
- **Jauhkan data dari repositori.** Jangan pernah commit transkrip sesi, data
  chat pribadi, secret, file model, atau backup library. Direktori runtime
  `/data/`, `.build/`, dan `node_modules/` di-Git-ignore.
- **Bersihkan bukti.** Di issue dan komentar, hapus nama, path, alamat email,
  informasi akun, kredensial, kode pairing, dan detail repositori privat.
  Gunakan teks karangan dan proyek sementara setiap kali memungkinkan.
- **Laporkan dengan jujur.** Jangan mengklaim satu test, build, atau
  verifikasi lulus kecuali memang berjalan dan lulus; sebutkan check yang
  benar-benar Anda jalankan dan yang masih belum terverifikasi.

## Alur kerja branch dan pull request

Semua perubahan mencapai `main` melalui pull request: ruleset
**Protect Main** di repositori ini memerlukan PR untuk setiap perubahan ke
branch default dan memblokir penghapusan branch serta force push di sana.

1. **Buka atau temukan issue.** Bug report memakai
   [template bug report](../../../.github/ISSUE_TEMPLATE/bug_report.md); usulan
   fitur bisa berupa issue biasa yang menjelaskan motivasi, perilaku yang
   diharapkan, dan verifikasinya.
2. **Buat branch dengan nama yang jelas** dari `main`, seperti `local-chat`,
   `session-menu`, atau `fix-streaming`. Jangan pernah bekerja langsung di
   `main`.
3. **Buat commit kecil yang bermakna**, periksa setiap staged diff, dan jalankan
   check yang relevan secara lokal (`swift test`, `npm test`, atau script tool
   yang Anda sentuh).
4. **Buka pull request** terhadap `main` yang menjelaskan perubahannya,
   verifikasi yang Anda jalankan, dan semua batasan yang tersisa. Rujuk issue
   dengan closing keyword seperti `Fixes #123` ketika PR itu benar-benar
   menyelesaikannya; issue baru tertutup ketika rujukan itu mendarat di branch
   default.
5. **Review.** Pemilik me-review dan meng-merge PR ke `main`. Push ke branch
   yang sudah disetujui setelah push pertama bersifat rutin; force push
   memerlukan persetujuan eksplisit. Tetap responsif terhadap feedback review
   di thread yang relevan.

## Laporan keamanan dan privasi

Chipmunk menyimpan data pribadi secara lokal: tidak ada kredensial, transkrip,
atau kode pairing yang seharusnya masuk ke issue publik, commit, atau fixture
test. Untuk kemungkinan masalah keamanan atau privasi, hubungi pemilik secara
privat (seperti yang disarankan
[template bug report](../../../.github/ISSUE_TEMPLATE/bug_report.md)) alih-alih
membuka issue yang sepenuhnya publik beserta detailnya.

## Kontribusi AI

Tool AI bisa membantu pengembangan. Ketika Anda berkontribusi dengan bantuan
assistant AI:

- **Verifikasi semua yang diklaim assistant.** Jalankan build, test, dan
  workflow pengguna, lalu laporkan hasil sebenarnya di deskripsi PR.
- **Jaga agar perubahan bisa direview.** Minta bagian-bagian kecil dengan input
  dan acceptance criteria yang jelas alih-alih satu generasi besar.
- **Atribusi.** Kontribusi AI diakui melalui co-author credit hanya ketika
  maintainer secara eksplisit memintanya; kontributor tidak perlu menambahkan
  co-author credit secara default. Lihat bagian
  [Development attribution](../../../README.md#development-attribution) di
  README untuk pernyataan lengkapnya.

## Lisensi

Dengan berkontribusi, Anda setuju bahwa kontribusi Anda dilisensikan di bawah
[MIT License](../../../LICENSE), lisensi yang sama dengan proyeknya.

## Langkah berikutnya

- [README](../../../README.md) — fitur, quick start, pilihan model, dan
  privasi.
- [Panduan pengguna](../../../docs/User-guide.md) — pemakaian sehari-hari,
  termasuk prototipe asli.
- [Status roadmap Mac](../../../docs/Mac-roadmap-status.md) — cakupan saat ini
  dan kualifikasi yang tersisa.
- [V1_PROGRESS.md](../../../V1_PROGRESS.md) — log pengembangan dan verifikasi.
- [Catatan rilis](../../../docs/Release-notes-1.0.0.md) — cakupan preview
  1.0.0.

<sub>Diterjemahkan dari commit sumber berbahasa Inggris <a href="https://github.com/ChipmunkLabs/chipmunk/commit/5d27b54">5d27b54</a>; dokumen berbahasa Inggris yang menjadi acuan resmi.</sub>