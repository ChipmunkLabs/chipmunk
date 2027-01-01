<p align="center">
  <img src="../../../Sources/ChipmunkApp/Resources/Chipmunk.png" width="140" alt="Ikon app Chipmunk" />
</p>

<h1 align="center">Chipmunk</h1>

<p align="center"><strong>Model Anda. Ruang kerja Anda. Keputusan Anda.</strong></p>

<p align="center">Ruang kerja AI yang mengutamakan local untuk macOS, dengan pendamping iPhone yang masih dikembangkan.</p>

<p align="center">
  <a href="#mulai-cepat">Mulai cepat</a> ·
  <a href="#ruang-kerja">Fitur</a> ·
  <a href="#pilihan-model">Model</a> ·
  <a href="../../../docs/User-guide.md">Panduan pengguna</a> ·
  <a href="#status-proyek">Status proyek</a> ·
  <a href="CONTRIBUTING.md">Kontribusi</a>
</p>

<p align="center"><a href="../../../README.md">English</a> · <a href="../../../README.ko.md">한국어</a> · <a href="../../../README.zh-CN.md">简体中文</a> · <a href="../zh-TW/README.md">繁體中文</a> · <a href="../es/README.md">Español</a> · <a href="../fr/README.md">Français</a> · <a href="../de/README.md">Deutsch</a> · <a href="../hi/README.md">हिन्दी</a> · <a href="../ar/README.md">العربية</a> · <a href="../bn/README.md">বাংলা</a> · <a href="../pt-BR/README.md">Português (Brasil)</a> · <strong>Bahasa Indonesia</strong> · <a href="../ur/README.md">اردو</a> · <a href="../ru/README.md">Русский</a> · <a href="../ja/README.md">日本語</a> · <a href="../pcm/README.md">Nigerian Pidgin</a> · <a href="../ar-EG/README.md">العربية (مصر)</a> · <a href="../README.md">Indeks</a></p>

Chipmunk bringing together percakapan sehari-hari, personal assistant, dokumen,
dan coding yang selalu dimulai dengan persetujuan Anda dalam satu app native.
Pakai satu model di Mac Anda, biarkan pekerjaan Anda tersusun rapi secara lokal,
dan lanjutkan lewat perangkat yang dipasangkan ketika host Anda tersedia. Anda
sendiri yang menentukan file, akun, dan operasi mana yang boleh diakses
assistant tersebut.

> **Status pengembangan:** macOS 1.0.0 (100) tersedia sebagai New Year Preview
> di GitHub untuk evaluasi oleh pemilik proyek tepercaya yang menjalankannya
> sendiri. Ini bukan rilis produksi yang terkualifikasi untuk pelanggan atau
> sudah notarized. Pendamping iPhone sudah terverifikasi melalui simulator dan
> build tanpa signature; instalasi serta pairing perangkat asli masih perlu kualifikasi.

## Mulai cepat

### macOS

Sudah punya app Mac yang sudah ter-build? Buka saja. Profil baru yang memenuhi
syarat akan otomatis memilih model on-device gratis dari Apple ketika tersedia,
tanpa server, API key, akun, atau fallback ke cloud. Ketika tidak tersedia,
Chipmunk menjelaskan alasannya dan menawarkan penyiapan local server secara
eksplisit; menjelajahi Chat, Artifacts, dan file proyek tetap tersedia tanpa
model.

Building dari source memerlukan full Xcode yang sudah dipilih serta satu Mac
Apple silicon untuk paket lokal yang sudah diuji. Target deployment minimum app
ini adalah macOS 13.0; fitur individual memiliki persyaratan OS, hardware, atau
koneksi tersendiri.

Dari root repositori:

```bash
swift build
bash Tools/qualify-local.sh
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

Untuk mem-build dan memverifikasi kandidat lokal yang sudah dioptimasi
(termasuk Python worker opsional yang dibatasi secara terpisah):

```bash
python3 Tools/IsolatedRunner/prepare-runtime.py --fetch
CHIPMUNK_ISOLATED_RUNNER=require CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh release --candidate
bash Tools/verify-candidate.sh --launch
bash Tools/verify-candidate.sh --isolated
bash Tools/verify-candidate.sh --local-startup
python3 Tools/build-input-manifest.py --write .build/out/v1/Build-Inputs.sha256
python3 Tools/build-input-manifest.py --verify .build/out/v1/Build-Inputs.sha256
```

Diagnostik startup lokal membuka satu profil sementara (disposable) terhadap
loopback stream sintetis, termasuk riwayat tersimpan dan token yang dilaporkan.
Diagnostik ini tidak memanggil model maupun akun provider sungguhan. Gunakan
`bash Tools/qualify-local.sh --help` untuk fixture layout native dan toolchain
lokal yang bersifat opt-in.

Pinned Python runtime diambil oleh langkah build yang eksplisit, bukan pada
saat aplikasi dipakai. Kandidat yang sudah bundled tidak perlu memasang Python
untuk isolated check. App biasa juga bisa di-build tanpa cache opsional itu.

Mulailah dengan library sementara (quit semua proses Chipmunk yang sudah
berjalan lebih dulu):

```bash
open -n .build/out/v1/Chipmunk.app --args --temporary-library
```

Temporary mode memisahkan data app; ini **bukan** OS sandbox.
[isolated Python check](../../../docs/Isolated-Python.md) yang opsional adalah
worker terpisah yang dibatasi App Sandbox dan hanya tersedia pada build yang
membundel runtime yang sudah terverifikasi. Worker itu menjalankan satu
synchronous unittest yang sudah direviu eksplisit di dalam satu salinan
sementara. Ia tidak pernah menulis ke proyek asli dan tidak kembali ke trusted
check biasa. Run proyek lainnya tetap memakai izin Mac seperti biasanya.

Untuk instalasi, rollback, dan sistem yang didukung, baca
[panduan rilis Mac](../../../docs/Mac-release.md). Public preview disediakan
sebagai ZIP dengan checksum yang cocok, bukan installer yang sudah notarized.

### Menginstal rilis GitHub

Unduh ZIP preview saat ini beserta checksum SHA-256 yang cocok dari
[halaman GitHub Releases resmi](https://github.com/ChipmunkLabs/chipmunk/releases).
Paket Mac yang sudah diuji adalah Apple silicon (arm64); macOS 13.0 adalah
target deployment-nya, bukan jaminan bahwa setiap fitur berjalan di OS itu.
Apple Intelligence memerlukan Mac yang memenuhi syarat pada macOS 26 atau
lebih baru. Sebaiknya pilih rilis yang **Developer ID-signed dan
Apple-notarized**.

Di Mac, verifikasi arsip tersebut terhadap checksum dari rilis yang sama
(misalnya, di Terminal pada folder Downloads, jalankan
`shasum -a 256 -c "YOUR-ARCHIVE.zip.sha256"`, mengganti contoh itu dengan nama
berkas checksum yang Anda unduh). Jangan instal ketika nilainya berbeda. Klik
dua kali ZIP yang sudah terverifikasi untuk mengekstraknya, lalu pindahkan
seluruh bundle `Chipmunk.app` ke Applications. Jika Anda mengganti build yang
lebih lama, quit Chipmunk, cadangkan library Anda, dan simpan satu salinan app
sebelumnya sebelum membuka app yang baru.

Preview lokal atau komunitas yang berlabel jelas boleh berupa ad-hoc signed
alih-alih Apple-notarized. macOS bisa memperingatkan bahwa ia tidak dapat
memverifikasi pengembangnya. Checksum yang cocok hanya memeriksa unduhan
terhadap checksum yang dipublikasikan; dengan itu sendiri, checksum belum
menetapkan kepercayaan pada penerbitnya.

Hanya ketika Anda mempercayai sumbernya dan sudah memverifikasi unduhannya,
coba buka app-nya, lalu ikuti
[petunjuk persetujuan per-app dari Apple](https://support.apple.com/en-us/102445)
pada **System Settings → Privacy & Security → Open Anyway** jika opsi itu
tersedia. Ini opsional, bukan keharusan untuk build yang sudah notarized, dan
tidak membuat app menjadi Apple-trusted. Jangan menonaktifkan Gatekeeper atau
mengesampingkan peringatan malware. Jika ragu, build dari source atau tunggu
rilis yang sudah notarized.

Settings → Help & shortcuts berisi tombol **Check for updates** yang opsional.
Tombol itu hanya memeriksa rilis stabil publik terbaru di GitHub ketika Anda
mengkliknya, tidak pernah mengunduh atau menjalankan update, dan tidak memakai
kredensial GitHub Anda. Versi preview/prerelease bukan bagian dari pemeriksaan
rilis stabil ini; periksa halaman Releases secara manual untuk preview. Rilis
publik tetap terpisah dari kandidat review lokal. Maintainer dapat memakai
[panduan penandatanganan rilis](../../../docs/Release-signing.md) untuk build
Apple-notarized yang terpisah serta workflow GitHub yang diproteksi secara
opsional.

### Pendamping iPhone

Buka [Phone/Chipmunk.xcodeproj](../../../Phone/Chipmunk.xcodeproj) di Xcode.
Untuk tes simulator dan build iOS generik tanpa signature, ikuti
[panduan pendamping iPhone](../../../Phone/README.md). Instalasi iPhone yang
sesungguhnya, signing, dan pairing dengan perangkat privat tetap menjadi
langkah terpisah yang memerlukan persetujuan pemilik.

## Ruang kerja

Lihat [review fitur dan rilis desktop native](../../../docs/Desktop-product-research.md)
untuk referensi desain dan pratinjau antarmuka sintetis, serta
[product sprint terpadu](../../../docs/Sustained-product-sprint.md) untuk
screenshot native yang lebih baru dan cakupan verifikasinya.

| Fitur | Apa yang bisa Anda lakukan |
| --- | --- |
| Chat | Stream balasan, memilih konteks lokal secara persis, bercabang dari satu turn tersimpan, memberi bookmark pada pesan, berpindah Chat dengan keyboard, membuka jendela referensi read-only, memulihkan draft, dan mengelompokkan Projects di dalam Sections. |
| Chip | Personal assistant dengan mode chat, coaching, quiz, dan brainstorm. Thread tersimpan tetap terpisah per provider. |
| MiniChips | Bekerja dengan teammate bernama di shared room atau direct message. Me-review secara independen dan berurutan, atau secara eksplisit memakai bounded parallel batch pada local API yang kompatibel, lalu menyintesiskan dan menyimpan laporan tugas yang attributable. |
| Code | Mencari file/simbol yang terindeks, memeriksa commit Git lokal dan diff persisnya, menyusun rencana multi-file source yang sudah direviu eksplisit, memulihkan setup Guided coding task, mem-pratinjau edit, dan menyetujui named check run dengan exit code sungguhan serta bukti test yang teramati. |
| Code Review | Memeriksa diff pull-request lokal dan GitHub, membandingkan revisi, membuat catatan per baris, dan meminta review dari model lokal. |
| Artifacts | Penyuntingan split source/preview native, Find dan outline lokal, revisi selected-text yang sudah direviu, filter project/tag dan tautan artifact terkait, memo bersumber source serta review citation, progres checklist, penyuntingan tabel Markdown/CSV yang bounded, riwayat dan teks versi, PDF ala cetak, ekspor single-artifact yang portabel, atau paket multi-artifact yang dicentang. |
| Schedule | Membuat rutinitas personal yang sudah direviu dengan sumber lokal, time zone, dan quiet hours, memeriksa inbox, serta secara opsional menjeda run otomatis atau mengaktifkan notifikasi hasil macOS generik. |
| Activity | Membuka tujuan review tertunda, tugas, hasil, dan local-receipt terbaru dari satu halaman lokal, atau me-review satu digest terpilih untuk copy, Artifact, atau draft Chip. |
| Device Link | Memasangkan Mac atau iPhone secara eksplisit, menjelajahi aktivitas live dan diff persis yang ditawarkan, membandingkan draft, membagikan teks tersimpan yang sudah selesai secara eksplisit, dan memakai bounded memory-only cached read. Coding Monitor, read-only penuh, dan grant kontrol bersifat terpisah. |
| Menu bar, Scratchpad, dan Desktop Chip | Membuka shortcut ruang kerja, melihat status model, penggunaan lokal, dan aktivitas outstanding yang sudah disamarkan, menyunting teks Scratchpad terpilih, serta secara opsional mendikte on-device dan memakai floating companion. |
| Stats | Permintaan sungguhan, token input/output yang dilaporkan provider ketika tersedia, penggunaan per route, total rolling 24 jam/7 hari, dan batas permintaan tingkat app yang opsional beserta timing slot berikutnya. |
| Storage and backups | Mengukur storage per kategori, mem-pratinjau pembersihan hasil baca lama yang memenuhi syarat atau versi Artifact antara, serta mencadangkan atau memulihkan library lokal. Tidak ada penghapusan otomatis. |

**Shortcut sehari-hari:** `⌘N` memulai satu chat, `⌘F` mencari teks di
percakapan saat ini, `⌘G` dan `⇧⌘G` berpindah antar hasil, `⌘K` membuka
command, `⌥⌘J` berpindah chat, dan `⌥⌘F` mencari ruang kerja lokal yang
tersimpan di seluruh chat, artifact, percakapan Chip pada provider aktif, room
MiniChips, dan schedule. Gunakan tombol file atau `@file` untuk mem-pratinjau
teks, teks PDF yang diekstrak secara lokal, atau OCR gambar on-device sebelum
menyisipkan satu referensi. Hanya teks yang sudah direviu yang disisipkan;
dokumen atau gambar asli tidak pernah terunggah secara implisit. Route cloud
berbasis key yang didukung secara terpisah menawarkan pratinjau gambar persis
dan review unggah sekali pakai. Binary dinormalisasi dan tidak disimpan dalam
riwayat chat. Gunakan `@` untuk memilih referensi atau teammate yang sudah
direviu dan `/` untuk aksi atau template prompt. Buka **Saved prompts** (ikon
bookmark) di chat atau MiniChips untuk membuat dan memakai ulang workflow
pengisian-sendiri Anda, mem-pratinjau teks yang sudah terisi, dan menyisipkannya
tanpa mengirim. Di satu project chat, ikon note membuka brief per proyek;
gunakan tombol review konteks untuk secara eksplisit menyertakan revisi persis
itu dalam satu balasan lokal. Review cloud memiliki kontrol brief terpisah yang
tidak tercentang. Pengiriman biasa maupun linked tidak menyertainya secara
otomatis.

Pilih dan urutkan ulang tool opsional di **Settings → Sidebar** atau
**More → Customize sidebar**. Menu More yang normal hanya berisi tool yang
disembunyikan dan aksi customization.

Buka Settings dengan `⌘,`. **General** menyimpan shortcut pengiriman pilihan
Anda, instruksi balasan default yang opsional, ukuran teks, lebar membaca,
perilaku saat launch, dan live reply following.
**Local models** berisi penemu katalog server loopback-only yang eksplisit;
**Cloud models** mengelola route API opsional; **Usage & limits** menampilkan
penggunaan tercatat yang sebenarnya dan batas permintaan lokal yang opsional.
**Privacy & access** menautkan langsung ke grant plugin, perangkat yang
dipasangkan, dan schedule, sementara **Data & backup** menangani lokasi library
dan recovery. Panel menu bar menawarkan aksi ruang kerja cepat, ringkasan
status model yang aman, penggunaan terbaru, pengaturan model langsung ketika
setup atau reconnection diperlukan, serta kontrol show/hide Desktop Chip.
Pilih warna aksen kustom di **Settings → Appearance**, atau impor/ekspor
berkas `.chiptheme` yang bounded dan hanya berisi data, dengan pratinjau
kontras light/dark. Di **Menu bar & Chip**, pilih maskot Pixel klasik, Plush
Chip full-bodied, atau impor hingga delapan gambar PNG/JPEG pribadi ke library
lokal Anda. Pilihan Pixel yang sudah ada tetap tersimpan. Gambar pribadi
memakai gerakan lembut dan penanda status.

<p align="center">
  <img src="../../../docs/images/desktop-chip-plush-preview.png" width="540" alt="Plush Chip full-body asli dalam dua belas pose aktivitas" />
  <br /><sub>Status aktivitas Plush Chip dari renderer native.</sub>
</p>

Susun **Sections → Projects → chat** di sidebar. Buat satu section, lalu buat
atau pindahkan proyek ke dalamnya; proyek tanpa section tetap berada di area
Sections. Chat standalone bisa langsung menjadi bagian dari satu section. Chat
yang di-pin atau diarsipkan mendapat prioritas tampilan. Menghapus satu
section tidak pernah menghapus proyek, percakapan, draft, tautan folder, atau
permission policy-nya.

<p align="center">
  <img src="../../../docs/images/stats-preview.png" width="720" alt="Chipmunk Stats yang menampilkan contoh jumlah permintaan, token, dan batas penggunaan rolling yang opsional" />
  <br /><sub>Stats dalam dark mode, dengan contoh penggunaan sintetis.</sub>
</p>

Stats memuat grafik aktivitas rolling yang mudah diakses untuk upaya tercatat
dan hasil yang selesai, bukan kuota akun provider yang disimpulkan sendiri.

<p align="center">
  <img src="../../../docs/images/usage-activity-preview.png" width="620" alt="Grafik aktivitas penggunaan rolling native yang menampilkan hasil selesai dan upaya tercatat lainnya" />
  <br /><sub>Aktivitas penggunaan native yang sebenarnya dengan upaya tercatat sintetis.</sub>
</p>

**Data &amp; backup → Optimize library storage** mem-pratinjau hasil scheduled
lama dan revisi artifact antara yang memenuhi syarat. Setiap kategori punya
konfirmasi tersendiri; chat, artifact, file proyek, kredensial, dan backup saat
ini yang berada di tempat lain tidak dihapus oleh fitur ini.

<p align="center">
  <img src="../../../docs/images/storage-optimization-preview.png" width="690" alt="Review optimasi storage library native dengan hasil scheduled lama dan opsi revisi artifact yang tepat sasaran" />
  <br /><sub>Review storage lokal yang sebenarnya dengan rekaman sintetis sementara.</sub>
</p>

<p align="center">
  <img src="../../../docs/images/settings-preview.png" width="720" alt="Chipmunk Settings yang bisa dicari dengan kategori ruang kerja, model, privasi, dan library" />
  <br /><sub>Settings: preferensi yang umum tersedia di satu tempat.</sub>
</p>

Lihat [panduan pengguna ruang kerja](../../../docs/User-guide.md#workspace)
untuk kontrol, shortcut, fitur individual, dan batasannya.

<p align="center">
  <img src="../../../docs/images/workspace-search-preview.png" width="650" alt="Pencarian ruang kerja lokal terpadu dengan hasil dokumen dan tugas sintetis" />
  <br /><sub>Pencarian ruang kerja berjalan secara privat dan tidak memakai panggilan model.</sub>
</p>

**Catatan pribadi Chip:** opsional, preferensi lokal yang ditulis pemilik untuk
setiap provider terpilih. Review/edit catatan tersebut dan secara eksplisit
menyertainya dalam satu balasan Mac berikutnya; tidak ada penambangan memori
otomatis, pembagian lintas provider, atau grant ke perangkat remote.

### Team review MiniChips

Gunakan **Team review** di room MiniChips untuk memilih beberapa kontributor
independen dan, secara opsional, satu final synthesizer terpisah. Masing-masing
menerima brief yang sama tanpa dipengaruhi laporan sebelumnya; synthesizer
kemudian menggabungkan kontribusi yang sudah selesai dan mengidentifikasi
ketidaksepakatan atau verifikasi yang masih tersisa. Review rencana penerima
sebelum mengirim, hentikan atau lanjutkan pekerjaan yang belum selesai, dan
simpan laporan tugas yang attributable di Artifacts. Route HTTP lokal bisa
secara eksplisit menjalankan dua atau tiga permintaan independen dalam satu
waktu; server yang kompatibel boleh mengantrekannya. Apple Intelligence memakai
eksekusi serial. Batch yang sebagian tidak pernah menjalankan ulang atau
menyintesiskan laporan yang belum lengkap secara otomatis. Satu retry memverifikasi
route dan profil paralel yang semula.

Sequential handoff biasa dan percakapan teammate yang privat tetap tersedia.
Untuk structured team review, retry mempertahankan profil dan model turn yang
semula. Jika peran, instruksi, atau model yang sudah teresolusi dari satu
teammate yang belum selesai berubah, kembalikan pilihan itu atau mulai review
baru. Sequential handoff biasa bisa memakai profil/model saat ini untuk
pekerjaan yang belum selesai, jadi periksa atribusi laporan sebelum membandingkan
run. [Panduan workflow MiniChips](../../../docs/User-guide.md#minichips).

<p align="center">
  <img src="../../../docs/images/minichips-plan-preview.png" width="720" alt="Room MiniChips dengan tiga teammate terpilih, rencana review independen, dan satu draft tugas" />
  <br /><sub>Rencana review MiniChips dengan teks tugas sintetis dan label model lokal.</sub>
</p>

### Coding dengan bukti

Coba **Code** (⌘6) dari satu chat baru. **Create practice project…** menawarkan
dua tantangan Python kecil. Pilih **Count pages**, review setiap file di satu
folder sementara, lalu pilih **Review guided repair**. Sebelas rekaman dalam
halaman berisi lima seharusnya membutuhkan tiga halaman. Periksa baseline untuk
melihat di mana kode asli kehilangan satu.

Untuk folder tepercaya Anda sendiri, buka **More → Code → Guided coding task**.

1. Pilih proyek, file yang sudah ada dan relevan, serta satu named check yang
   didukung.
2. Review perintah persisnya dan setujui satu baseline run.
3. Susun draft perubahan atau biarkan model lokal mengusulkan pengganti hanya
   dengan snapshot source yang sudah Anda review dan cuplikan test-output yang
   sebenarnya.
4. Review setiap diff. Untuk usulan Python yang memenuhi syarat,
   **Test a copy…** memungkinkan Anda menjalankan satu unittest yang dilindungi
   di dalam worker terbatas yang sudah bundled sebelum menulis. Anda bisa
   kembali ke editor atau secara eksplisit menerapkan edit tersebut.
5. Setujui verification run secara terpisah. Periksa exit status yang sebenarnya
   dan apakah runner melaporkan test yang benar-benar dijalankan. Nol test yang
   cocok atau jumlah output yang belum terkonfirmasi bukan named check yang
   terverifikasi. Jika gagal, tersedia hingga tiga ronde perbaikan yang
   dikendalikan pemilik selama bukti mendukungnya.

**Save checkpoint… → Minimal JSON** mencatat jumlah file dan hasil teramati
tanpa perintah, path, log, tujuan, maupun teks proyek. **Preview receipt…**
menampilkan ringkasan yang sama yang bisa dibaca pendamping iPhone secara
offline. Ekspor itu menggambarkan satu run yang sudah lewat dan tidak membawa
kewenangan untuk menjalankan, menyunting, atau memasangkan.

Pengaturan khusus Code memungkinkan Anda menyesuaikan ukuran font, warna
syntax, gutter nomor baris, dan indentasi default tanpa mengubah byte proyek.

<p align="center">
  <img src="../../../docs/images/code-settings-preview.png" width="380" alt="Pengaturan Code native dengan kontrol ukuran font, gutter, syntax, dan indentasi" />
  <br /><sub>Preferensi editor Code native, diambil dengan source sintetis.</sub>
</p>

Ruang kerja Code native memuat tab, source berwarna syntax, dan editor
working-copy dengan nomor baris, Find, indentasi, serta undo/redo native.
Menyimpan working copy membuka diff yang persis; ia tidak mengubah proyek secara
diam-diam. Satu Guided task bisa meminta named test yang sudah direviu eksplisit
atau observasi isolated Python yang memenuhi syarat sebelum menampilkan satu
perbaikan.

<p align="center">
  <img src="../../../docs/images/coding-workspace-preview.png" width="720" alt="Ruang kerja Chipmunk Code native yang menampilkan guided task, tab file, source berwarna syntax, dan kontrol review eksplisit" />
  <br /><sub>Ruang kerja Code native yang sebenarnya, diambil dengan source sintetis sementara.</sub>
</p>

Code juga mencakup pembuatan eksklusif satu file source/teks yang sudah
direviu di bawah folder proyek yang sudah ada, navigasi diagnostik yang
dikenali, serta recovery/undo multi-file berbasis journal selama versi file
tersimpan masih cocok.

Journal edit mendukung recovery dan undo versi persis dari edit tersimpan.
Recovery guided task menyimpan setup goal/path/runner yang sudah diperiksa,
receipt yang bounded, dan fingerprint file; memulihkan satu setup tetap
memerlukan review source dan baseline yang baru. Tidak ada persetujuan sebelumnya
yang dipakai ulang. **Plan** hanya meminta kandidat yang sudah direviu dengan
pratinjau source eksplisit. **Git history** menawarkan perbandingan commit dan
branch lokal yang read-only serta ringkasan salinan yang bounded dan tanpa
source; **Working changes** secara terpisah mendukung unstage index-only yang
sudah direviu dan undo tersimpan yang persis tanpa mengubah file di disk.
**Project Search** memberi navigasi teks/simbol versi persis.

Tidak ada yang diterapkan atau dijalankan ulang hanya karena satu model
mengusulkannya. Check runner memakai preset perintah yang didukung, bukan
perintah shell buatan model yang bebas. Script proyek berjalan dengan izin akun
Anda; jalankan check hanya di proyek tepercaya. Review perubahan dan hasil test
sendiri.

Check Gradle dan Maven memerlukan JDK lokal yang kompatibel dan runner yang
bisa dijalankan atau project wrapper yang didukung. Check Rust dan Go memakai
pengaturan dependensi offline; pytest memerlukan runner yang terpasang dan
konfigurasi root yang eksplisit. Preset .NET VSTest dan build-only memerlukan
manifest root yang tidak ambigu dan dependensi yang sudah dipulihkan
sebelumnya. Flag offline bukan sandbox jaringan; kode build dan bootstrap
wrapper tetap memegang izin akun Mac.

[Panduan coding tugas nyata](../../../docs/Coding-real-task-guide.md) ·
[Roadmap dan rencana benchmark saat ini](../../../docs/ROADMAP-delivery-audit.md) · [Fixture perbandingan coding yang reproducible](../../../docs/Coding-comparison-fixtures.md)

### Code Subagents

Implementasi saat ini menambahkan **Subagents** di Code untuk review terpandu
atas snapshot source yang dipilih secara eksplisit (hingga enam file, 48 KB).
Pilih 2–6 peran reviewer yang berbeda, periksa source dan jumlah panggilan yang
diusulkan, lalu setujui review yang bounded tersebut. Setiap peran menerima
konteks yang independen. Apple Intelligence berjalan serial; pilih secara
eksplisit gelombang dua atau tiga kontributor pada route HTTP lokal yang
kompatibel. Server bisa mengantrekan permintaan. Sintesis opsional hanya
berjalan setelah semua kontributor yang diperlukan berhasil. Hentikan review
itu atau simpan hasilnya yang sudah beratribusi di Artifacts. Hingga 24 laporan
terscope di-checkpoint secara lokal dengan status selesai dan terputus,
inspect/rename/delete serta ekspor Artifact yang eksplisit, dan tidak pernah
diputar ulang secara otomatis. Subagents tidak menjalankan test, menyunting
file, memanggil tool, mengirim pesan, atau melakukan write eksternal. Tes
fixture lokal dan satu tugas reviewer/sintesis on-device Apple yang sebenarnya
memverifikasi panggilan independen dan handoff artifact tersebut. Temuan model
tetap memerlukan verifikasi manusia. Review paralel menyediakan stream terpisah
dan checkpoint parsial yang tahan lama, bukan retry otomatis atau jaminan
kecepatan. Ini bukan autonomous coding maupun bukti kesetaraan OpenCode/Grok.

## Pilihan model

| Sumber model | Setup | Tempat inference berjalan |
| --- | --- | --- |
| Apple Intelligence | Pilih Apple Intelligence di model picker ketika tersedia. | Model sistem on-device Apple di Mac |
| Model lokal yang kompatibel | Hubungkan server OpenAI-compatible loopback (misalnya oMLX, Ollama, atau LM Studio) lalu pilih satu model. | Server lokal pilihan Anda |
| OpenAI / Anthropic / Gemini / Grok API | Sediakan API key Anda sendiri dan review setiap permintaan cloud yang diusulkan. Secara opsional ingat key itu di Mac ini melalui Keychain; reconnect secara eksplisit. | Provider eksternal yang dipilih; biaya bisa berlaku |

Chipmunk punya workflow lokal oMLX/Qwen dan on-device Apple yang sudah
terverifikasi. Kompatibilitas server, model, dan tool bergantung pada runtime
yang Anda pilih; tabel itu tidak menyiratkan bahwa setiap model atau
konfigurasi sudah terkualifikasi. Permintaan cloud bersifat opsional, dan tidak
ada perpindahan otomatis dari inference lokal ke route berbayar. Route teks
Gemini dan Grok yang opsional serta workflow remembered-key per provider
diverifikasi melalui transport sintetis lokal, bukan akun berbayar yang aktif.
Langganan Chat tidak otomatis memberi akses API.

**Penggunaan on-device Apple:** Apple mendokumentasikan
[tanpa biaya inference per permintaan](https://www.apple.com/newsroom/2025/09/apples-foundation-models-framework-unlocks-new-intelligent-app-experiences/) untuk model lokal, dengan batas pesan foreground tetap yang belum dipublikasikan. [Kondisi sistem bisa membatasi laju pekerjaan](https://developer.apple.com/videos/play/wwdc2026/8016/?time=977).
API key terpisah tidak diperlukan untuk route Apple bawaan Chipmunk. Route itu
memerlukan macOS 26 atau lebih baru, Mac yang memenuhi syarat, Apple
Intelligence yang aktif, dan asset bahasanya yang siap. Ukuran konteks,
dukungan bahasa, ketersediaan model, sumber daya sistem, dan konkurensi tetap
menetapkan batas. Ini bukan konteks tanpa batas atau jaminan generasi yang
tak terputus, dan Chipmunk tidak memakai route Private Cloud Compute milik
Apple untuk fitur ini.

[Detail setup model, kredensial, dan penagihan](../../../docs/User-guide.md#model-choices)

Buka **More → Stats** (atau `/stats`) untuk melihat jumlah yang direkam oleh
Chipmunk, penggunaan token sebenarnya ketika provider melaporkannya, dan batas
permintaan rolling yang bisa Anda pilih. Kuota provider yang tidak diketahui
atau waktu perpanjangan allowance tetap tidak diketahui; mengubah batas app
tidak mengubah langganan eksternal, tagihan, atau batas provider mana pun.

## Plugins

Extension memakai grant proyek dan koneksi layanan yang eksplisit. Write yang
sudah direviu punya izin terpisah dari pencarian dan merupakan keputusan sekali
pakai.

| Integrasi | Workflow yang tersedia |
| --- | --- |
| GitHub | Mencari issue/PR dan me-review diff; pembuatan issue dan komentar issue/PR yang sudah direviu melalui koneksi GitHub CLI yang diotorisasi. |
| Gmail | Mencari thread; me-review dan membuat draft, atau secara eksplisit mengonfirmasi satu email satu penerima dengan token manual yang diotorisasi. |
| Slack | Mencari pesan yang diizinkan; me-review dan mengunggah satu pesan mandiri ke channel yang sudah ada dan bukan shared tempat Anda terdaftar. |
| Linear | Mencari issue; me-review dan membuat satu issue di tim yang diotorisasi. |
| Sentry | Mencari error organisasi; me-review dan menambahkan komentar issue di organisasi yang terhubung. |
| Context7 | Mencari dokumentasi dan contoh library. |
| Brave Search | Mengambil tautan dan snippet hasil web. |

Baca [tabel layanan dan panduan koneksi](../../../docs/User-guide.md#plugins)
sebelum mengonfigurasi satu akun. Setiap write memerlukan grant tingkat proyek
yang eksplisit, token milik pemilik yang sudah ada dengan izin provider (atau
login GitHub CLI yang diotorisasi), dan persetujuan persis sekali jalan.
Chipmunk tidak meminta izin yang lebih luas secara otomatis. Koneksi search-only
tetap read-only; Brave dan Context7 tidak punya aksi write. Bulk send,
unggahan DM/shared-channel Slack, mutasi API yang bebas, pengiriman review PR,
dan write lain yang tidak terdokumentasi belum didukung. Kualifikasi
akun-provider aktif tetap terpisah.

Adapter native **Plugins → On this Mac · Calendar & Reminders** yang terpisah
mendukung otorisasi OS yang eksplisit, review agenda lokal yang bounded, dan
pembuatan event/reminder yang disetujui satu per satu. Adapter ini tidak
menyunting atau menghapus item yang sudah ada serta tidak membuat undangan.
Akun kalender yang dipilih bisa sinkron secara eksternal; izin OS dan perilaku
akun aktifnya masih memerlukan kualifikasi. Lihat
[panduan agenda native](../../../docs/User-guide.md#native-calendar-and-reminders).

Untuk extension Anda sendiri, buka **Plugins → Manage custom plugins…** untuk
mendaftarkan server MCP HTTP loopback lokal, menemukan tool yang
diumumkan server itu, memeriksa deskriptor lengkap dan argumen JSON yang
persis, lalu menyetujui satu panggilan secara eksplisit. Jalur protokol lokal
ini diverifikasi dengan server echo sementara sekaligus tes fixture. Ini bukan
remote connector generik maupun automatic tool runner; server kustom harus
dijalankan oleh pemiliknya, dan aksinya sendiri bisa mengakses file atau
jaringan lain. Tidak ada header bebas dan tidak ada panggilan tool otomatis.

## Data, privasi, dan izin

- Route lokal memakai host pilihan Anda dan library lokal. Permintaan cloud dan
  pencarian plugin mengungkapkan tujuannya secara eksplisit.
- Menautkan folder proyek tidak memberi akses model tanpa batas. Review isi
  file atau cuplikan terpilih sebelum mengirimkannya.
- Device Link terikat secara lokal; akses remote apa pun memerlukan koneksi
  privat Anda sendiri, fingerprint yang cocok, dan grant perangkat yang
  eksplisit.
- Pekerjaan terjadwal hanya berjalan selama Chipmunk terbuka dan Mac-nya
  tersedia.
- Output model dan hasil tool tidak diperlakukan sebagai otorisasi atau bukti
  bahwa satu aksi sudah selesai.

### Membawa artifact antar library (kualifikasi masih menunggu)

Gunakan menu opsi sebuah artifact untuk **Export portable artifact…**. Ekspor
judul, tipe, dan teks saat ini; secara opsional sertakan versi tersimpan atau
bukti source yang disalin. Salinan `.chipartifact` yang terpisah tidak
dienkripsi, jadi review kolom dan tujuan yang dipilih. Di Artifacts, pilih
**Transfer → Import portable artifact…**, review pratinjau, dan impor sebagai
artifact baru yang belum tertaut. Artifact yang sudah ada tidak pernah
ditimpa, dan salinan itu tidak membawa akses proyek, pin, identitas lokal, atau
kredensial provider. Ekspor plain-text tetap tersedia untuk editor biasa.

Untuk kumpulan dokumen yang saling terkait, pilih
**Transfer → Export artifact packet…** dan secara eksplisit centang 2–20
artifact. Review teks saat ini dan secara opsional sertakan versi tersimpan,
catatan source yang disalin, serta hubungan antar dokumen yang dicentang;
ketiga opsi tambahan itu mati secara default. `.chippacket` tanpa enkripsi
(batas 16 MB) tidak memuat ID lokal asli, tag, pin, grant proyek, maupun
kredensial. **Transfer → Import artifact packet…** mem-pratinjau manifest dan
membuat identitas artifact, revisi, dan source yang sama sekali baru serta
belum terfil dalam satu transaksi. Hanya hubungan yang ikut disertakan yang
dipetakan ulang di antara salinan baru ini. Workflow ini masih menunggu
kualifikasi kandidat gabungan akhir.

### Cadangkan dan pulihkan library

Gunakan **Settings → Data & backup → Back up** untuk mengekspor satu berkas
`.chipbackup` tanpa enkripsi. Pulihkan ke library terpisah; pilih library saat
launch, dan review schedule yang dipulihkan dalam keadaan tertunda sebelum
mengaktifkannya. Simpan berkas backup secara privat dan jangan pernah
membagikannya sebagai lampiran bug-report biasa.
[Petunjuk backup, restore, dan recovery](../../../docs/User-guide.md#back-up-and-restore-a-library).

## Status proyek

Chipmunk dikembangkan secara independen dan saat ini terkualifikasi sebagai
kandidat Mac lokal. Implementasinya mencakup komponen Swift native dan
prototipe Node/web asli yang dipertahankan. Gelombang pengembangan terbaru
mencakup fixture coding lokal sungguhan dengan output test sebenarnya dan satu
workflow perbaikan yang bounded. Tidak ada klaim keunggulan produk maupun
kompatibilitas universal yang tersirat.

- [Catatan rilis preview 1.0.0](../../../docs/Release-notes-1.0.0.md)
- [Rekaman progres dan verifikasi](../../../V1_PROGRESS.md)
- [Cakupan saat ini dan kualifikasi yang tersisa](../../../docs/Mac-roadmap-status.md)
- [Audit delivery roadmap dan rencana benchmark kompetitif](../../../docs/ROADMAP-delivery-audit.md)
- [Panduan rilis dan rollback Mac](../../../docs/Mac-release.md)
- [Device Link](../../../docs/Workspace-Device-Link.md) · [Mac Link satu item](../../../docs/Mac-Link.md)
- [Catatan pengujian prototipe Node asli](../../../docs/User-guide.md#original-nodeweb-prototype)

Interoperabilitas perangkat fisik, pemeriksaan akun-provider aktif,
accessibility, dan distribusi yang lebih luas masih menjadi langkah kualifikasi
yang terbuka. Untuk temuan yang reproducible, gunakan
[template bug report](../../../.github/ISSUE_TEMPLATE/bug_report.md). Bersihkan
log dan jangan pernah menyertakan kredensial, chat privat, atau kode pairing.

## Kenapa saya memulai Chipmunk

Saya memulai Chipmunk setelah menjalankan model lokal di Mac Studio saya dan
terhubung ke sana dari MacBook saya. Workflow itu memerlukan konfigurasi
terpisah, satu tunnel, dan satu CLI, dan saya tidak bisa melanjutkan
percakapan yang sama di ponsel saya secara andal. Saya menginginkan satu tempat
untuk pertanyaan biasa, bantuan personal, dan proyek tanpa harus membangun
ulang setup itu setiap kali. Chipmunk adalah upaya saya untuk membuat tool-tool
itu terasa seperti satu ruang kerja.

## Atribusi pengembangan

Kontribusi Claude Code ke Chipmunk dibuat dengan model AI yang saya host secara
lokal. Claude Code adalah tool yang dipakai untuk bekerja dengan model-model
tersebut.

Donghui Kim menentukan arah produk. Kontribusi AI diakui melalui co-author
credit hanya ketika Donghui secara eksplisit memintanya. Co-author credit tidak
ditambahkan secara default. Pengembangan dan verifikasi terdokumentasi di
[progress log](../../../V1_PROGRESS.md).

## Lisensi

[MIT](../../../LICENSE)

<sub>Diterjemahkan dari commit sumber berbahasa Inggris <a href="https://github.com/ChipmunkLabs/chipmunk/commit/5d27b54">5d27b54</a>; dokumen berbahasa Inggris yang menjadi acuan resmi.</sub>
