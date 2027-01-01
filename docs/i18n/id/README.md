<p align="center">
  <img src="../../../Sources/ChipmunkApp/Resources/Chipmunk.png" width="140" alt="Ikon aplikasi Chipmunk" />
</p>

<h1 align="center">Chipmunk</h1>

<p align="center"><strong>Model Anda. Ruang kerja Anda. Keputusan Anda.</strong></p>

<p align="center">Ruang kerja AI untuk macOS yang mengutamakan pemrosesan lokal, dengan aplikasi pendamping iPhone yang masih dikembangkan.</p>

<p align="center">
  <a href="#mulai-cepat">Mulai cepat</a> ·
  <a href="#ruang-kerja">Fitur</a> ·
  <a href="#pilihan-model">Model</a> ·
  <a href="../../../docs/User-guide.md">Panduan pengguna</a> ·
  <a href="#status-proyek">Status proyek</a> ·
  <a href="CONTRIBUTING.md">Kontribusi</a>
</p>

<p align="center"><a href="../../../README.md">English</a> · <a href="../../../README.ko.md">한국어</a> · <a href="../../../README.zh-CN.md">简体中文</a> · <a href="../zh-TW/README.md">繁體中文</a> · <a href="../es/README.md">Español</a> · <a href="../fr/README.md">Français</a> · <a href="../de/README.md">Deutsch</a> · <a href="../hi/README.md">हिन्दी</a> · <a href="../ar/README.md">العربية</a> · <a href="../bn/README.md">বাংলা</a> · <a href="../pt-BR/README.md">Português (Brasil)</a> · <strong>Bahasa Indonesia</strong> · <a href="../ur/README.md">اردو</a> · <a href="../ru/README.md">Русский</a> · <a href="../ja/README.md">日本語</a> · <a href="../pcm/README.md">Nigerian Pidgin</a> · <a href="../ar-EG/README.md">العربية (مصر)</a> · <a href="../README.md">Semua bahasa</a></p>

Chipmunk menyatukan percakapan sehari-hari, asisten pribadi, dokumen, dan
pemrograman yang mengutamakan persetujuan pengguna dalam satu aplikasi native.
Gunakan model di Mac Anda, kelola pekerjaan secara lokal, dan lanjutkan melalui
perangkat yang dipasangkan saat host tersedia. Anda sendiri yang menentukan
berkas, akun, dan operasi yang dapat diakses asisten.

> **Status pengembangan:** macOS 1.0.0 (100) tersedia sebagai New Year Preview
> di GitHub untuk evaluasi pada proyek tepercaya yang dijalankan sendiri oleh
> pemiliknya. Ini bukan rilis produksi yang telah dikualifikasi untuk pelanggan
> atau dinotarisasi Apple. Aplikasi pendamping iPhone telah diverifikasi melalui
> simulator dan build tanpa tanda tangan digital; instalasi dan pemasangan
> perangkat fisik masih perlu dikualifikasi.

## Mulai cepat

### macOS

Sudah punya aplikasi Mac yang telah dibangun? Langsung buka. Profil baru yang
memenuhi syarat otomatis memilih model gratis Apple yang berjalan langsung di
perangkat, jika tersedia, tanpa server, kunci API, akun, atau pengalihan ke cloud.
Jika tidak tersedia, Chipmunk menjelaskan alasannya dan menawarkan penyiapan
server lokal secara eksplisit. Anda tetap dapat menelusuri percakapan,
Artifacts, dan berkas proyek tanpa model.

Untuk membangun dari kode sumber, pilih Xcode lengkap dan gunakan Mac dengan
Apple silicon, sebagaimana paket lokal yang telah diuji. Target deployment
minimum aplikasi adalah macOS 13.0; setiap fitur memiliki persyaratan OS,
perangkat keras, atau koneksi tersendiri.

Dari direktori akar repositori:

```bash
swift build
bash Tools/qualify-local.sh
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

Untuk membangun dan memverifikasi kandidat lokal yang telah dioptimalkan
(termasuk worker Python opsional dengan pembatasan terpisah):

```bash
python3 Tools/IsolatedRunner/prepare-runtime.py --fetch
CHIPMUNK_ISOLATED_RUNNER=require CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh release --candidate
bash Tools/verify-candidate.sh --launch
bash Tools/verify-candidate.sh --isolated
bash Tools/verify-candidate.sh --local-startup
python3 Tools/build-input-manifest.py --write .build/out/v1/Build-Inputs.sha256
python3 Tools/build-input-manifest.py --verify .build/out/v1/Build-Inputs.sha256
```

Diagnostik startup lokal membuka profil sementara dengan aliran data loopback
sintetis, termasuk riwayat yang tersimpan dan token yang dilaporkan.
Diagnostik ini tidak meminta respons model maupun mengakses akun penyedia yang
sebenarnya. Gunakan `bash Tools/qualify-local.sh --help` untuk fixture tata letak
native dan toolchain lokal yang diaktifkan berdasarkan pilihan Anda.

Runtime Python dengan versi tetap diunduh pada langkah build yang eksplisit,
bukan saat aplikasi digunakan. Kandidat yang sudah membundel runtime tersebut
tidak memerlukan instalasi Python untuk pemeriksaan terisolasi. Aplikasi biasa
juga dapat dibangun tanpa cache opsional tersebut.

Mulailah dengan pustaka data sementara (hentikan dahulu semua proses
Chipmunk yang sedang berjalan):

```bash
open -n .build/out/v1/Chipmunk.app --args --temporary-library
```

Mode sementara memisahkan data aplikasi; ini **bukan** sandbox OS.
[Pemeriksaan Python terisolasi](../../../docs/Isolated-Python.md) yang opsional
menggunakan worker terpisah dengan pembatasan App Sandbox. Worker ini hanya
tersedia pada build yang membundel runtime terverifikasi. Worker menjalankan
satu unittest sinkron yang telah ditinjau secara eksplisit pada salinan
sementara. Worker tidak pernah menulis ke proyek asli atau beralih ke
pemeriksaan proyek tepercaya biasa. Eksekusi proyek lainnya tetap menggunakan
izin normal akun Mac.

Untuk instalasi, rollback, dan sistem yang didukung, baca
[panduan rilis Mac](../../../docs/Mac-release.md). Pratinjau publik disediakan
dalam bentuk ZIP beserta checksum yang cocok, bukan installer yang dinotarisasi
Apple.

### Menginstal rilis GitHub

Unduh ZIP pratinjau terbaru beserta checksum SHA-256 yang sesuai dari
[halaman GitHub Releases resmi](https://github.com/ChipmunkLabs/chipmunk/releases).
Paket Mac yang telah diuji menggunakan Apple silicon (arm64); macOS 13.0 adalah
target deployment-nya, bukan jaminan bahwa seluruh fitur berjalan di OS
tersebut. Apple Intelligence memerlukan Mac yang memenuhi syarat dengan macOS
26 atau lebih baru. Utamakan rilis yang **ditandatangani dengan Developer ID
dan dinotarisasi Apple**.

Di Mac, verifikasi arsip dengan checksum dari rilis yang sama. Misalnya,
di Terminal pada folder Downloads, jalankan
`shasum -a 256 -c "YOUR-ARCHIVE.zip.sha256"` dengan mengganti contoh nama
berkas checksum tersebut dengan berkas unduhan Anda. Jangan instal jika
nilainya berbeda. Klik dua kali ZIP yang telah diverifikasi untuk mengekstrak,
lalu pindahkan seluruh bundle `Chipmunk.app` ke Applications. Jika mengganti
build sebelumnya, hentikan Chipmunk, cadangkan pustaka data, dan simpan salinan
aplikasi sebelumnya sebelum membuka versi baru.

Pratinjau lokal atau komunitas yang berlabel jelas dapat menggunakan
penandatanganan ad-hoc, bukan notarisasi Apple. macOS mungkin memperingatkan
bahwa pengembang tidak dapat diverifikasi. Checksum yang cocok hanya
membandingkan unduhan dengan checksum yang diterbitkan; kecocokan itu tidak
dengan sendirinya menjamin bahwa penerbitnya dapat dipercaya.

Hanya jika Anda mempercayai sumbernya dan telah memverifikasi unduhan,
coba buka aplikasinya, lalu ikuti
[petunjuk persetujuan per aplikasi dari Apple](https://support.apple.com/en-us/102445)
di **System Settings → Privacy & Security → Open Anyway**, jika opsi tersebut
tersedia. Langkah ini opsional, tidak diperlukan pada build yang sudah
dinotarisasi, dan tidak membuat aplikasi dipercaya oleh Apple. Jangan
menonaktifkan Gatekeeper atau mengabaikan peringatan malware. Jika ragu,
bangun dari kode sumber atau tunggu rilis yang telah dinotarisasi.

Settings → Help & shortcuts memiliki tombol opsional **Check for updates**.
Tombol ini hanya memeriksa rilis stabil publik terbaru di GitHub ketika
diklik. Tidak ada pembaruan yang diunduh atau dijalankan, dan kredensial GitHub
Anda tidak digunakan. Versi preview/prerelease tidak termasuk dalam
pemeriksaan rilis stabil; lihat halaman Releases secara manual untuk memeriksa
pratinjau. Rilis publik tetap terpisah dari kandidat peninjauan lokal.
Maintainer dapat mengikuti [panduan penandatanganan rilis](../../../docs/Release-signing.md)
untuk build terpisah yang dinotarisasi Apple dan alur kerja GitHub opsional yang
dilindungi.

### Pendamping iPhone

Buka [Phone/Chipmunk.xcodeproj](../../../Phone/Chipmunk.xcodeproj) di Xcode.
Untuk pengujian simulator dan build iOS generik tanpa tanda tangan digital,
ikuti [panduan aplikasi pendamping iPhone](../../../Phone/README.md).
Instalasi pada iPhone fisik, penandatanganan digital, dan pemasangan perangkat
privat tetap memerlukan persetujuan pemilik secara terpisah.

## Ruang kerja

Lihat [tinjauan fitur dan rilis desktop native](../../../docs/Desktop-product-research.md)
untuk referensi desain dan pratinjau antarmuka sintetis, serta
[sprint produk terpadu](../../../docs/Sustained-product-sprint.md) untuk
tangkapan layar native yang lebih baru dan cakupan verifikasinya.

| Fitur | Yang dapat Anda lakukan |
| --- | --- |
| Chat | Menerima balasan secara streaming, memilih konteks lokal secara tepat, membuat cabang dari giliran percakapan yang tersimpan, menandai pesan, berpindah percakapan dengan keyboard, membuka jendela referensi hanya-baca, memulihkan draf, serta mengelompokkan Projects di dalam Sections. |
| Chip | Asisten pribadi dengan mode percakapan, pembinaan, kuis, dan curah gagasan. Utas yang tersimpan tetap dipisahkan menurut penyedia. |
| MiniChips | Bekerja dengan rekan tim bernama di ruang bersama atau pesan langsung. Lakukan tinjauan secara independen dan berurutan, atau pilih kelompok permintaan paralel yang terbatas pada API lokal yang kompatibel. Gabungkan hasil dan simpan laporan tugas dengan atribusi yang jelas. |
| Code | Cari berkas/simbol yang terindeks, periksa commit Git lokal dan diff yang tepat, susun rencana perubahan kode multiberkas untuk ditinjau secara eksplisit, pulihkan penyiapan Guided coding task, lihat pratinjau edit, dan setujui pemeriksaan bernama dengan kode keluar serta bukti pengujian yang sebenarnya. |
| Code Review | Periksa diff pull request lokal dan GitHub, bandingkan revisi, buat catatan per baris, dan minta peninjauan dari model lokal. |
| Artifacts | Penyuntingan native dengan panel kode sumber dan pratinjau, Find dan kerangka lokal, revisi teks terpilih yang ditinjau, filter proyek/tag dan tautan artifact terkait, memo berdasarkan sumber serta peninjauan sitasi, kemajuan daftar periksa, penyuntingan tabel Markdown/CSV terbatas, riwayat dan teks versi, PDF bergaya cetak, ekspor artifact tunggal portabel, atau paket beberapa artifact yang dicentang. |
| Schedule | Buat rutinitas pribadi yang ditinjau dengan sumber lokal, zona waktu, dan waktu tenang, periksa kotak masuk, serta pilih untuk menjeda eksekusi otomatis atau mengaktifkan notifikasi hasil macOS yang bersifat umum. |
| Activity | Buka tujuan tinjauan tertunda, tugas, hasil, dan bukti lokal terbaru dari satu halaman, atau tinjau ringkasan yang dipilih untuk disalin, disimpan sebagai Artifact, atau digunakan sebagai draf Chip. |
| Device Link | Pasangkan Mac atau iPhone secara eksplisit, telusuri aktivitas langsung dan diff yang ditawarkan secara tepat, bandingkan draf, bagikan teks tersimpan yang selesai secara eksplisit, serta baca dari cache terbatas yang hanya ada di memori. Izin Coding Monitor, akses hanya-baca penuh, dan kontrol diberikan secara terpisah. |
| Menu bar, Scratchpad, dan Desktop Chip | Buka pintasan ruang kerja, lihat status model, penggunaan lokal, serta aktivitas tertunda yang telah disamarkan, sunting teks Scratchpad terpilih, dan pilih untuk mendikte langsung di perangkat atau memakai pendamping mengambang. |
| Stats | Lihat permintaan yang benar-benar tercatat, token masukan/keluaran yang dilaporkan penyedia jika tersedia, penggunaan per jalur, total dalam rentang bergulir 24 jam/7 hari, dan batas permintaan aplikasi opsional beserta waktu slot berikutnya. |
| Storage and backups | Ukur penyimpanan berdasarkan kategori, lihat pratinjau pembersihan hasil pembacaan lama atau revisi Artifact perantara yang memenuhi syarat, serta cadangkan atau pulihkan pustaka data lokal. Tidak ada penghapusan otomatis. |

**Pintasan sehari-hari:** `⌘N` memulai percakapan, `⌘F` mencari teks di
percakapan saat ini, `⌘G` dan `⇧⌘G` berpindah antartemuan, `⌘K` membuka
perintah, `⌥⌘J` berpindah percakapan, dan `⌥⌘F` menelusuri ruang kerja lokal
yang tersimpan, termasuk percakapan, artifact, percakapan Chip pada penyedia
aktif, ruang MiniChips, dan jadwal. Gunakan tombol berkas atau `@file` untuk
melihat pratinjau teks, teks ekstraksi PDF lokal, atau OCR gambar langsung di
perangkat sebelum menyisipkan referensi. Hanya teks yang telah ditinjau yang
disisipkan; dokumen atau gambar asli tidak pernah diunggah secara implisit.
Jalur cloud berbasis kunci yang didukung secara terpisah menyediakan pratinjau
gambar yang tepat dan tinjauan unggahan sekali pakai. Berkas biner
dinormalisasi dan tidak disimpan dalam riwayat percakapan. Gunakan `@` untuk
memilih referensi atau rekan tim yang telah ditinjau dan `/` untuk tindakan
atau templat prompt. Buka **Saved prompts** (ikon penanda) di chat atau MiniChips
untuk membuat serta menggunakan kembali alur kerja isian, melihat pratinjau
teks yang diisi, dan menyisipkannya tanpa mengirim. Dalam percakapan proyek,
ikon catatan membuka ringkasan proyek. Gunakan tombol tinjauan konteks untuk
menyertakan revisi tersebut secara tepat dan eksplisit dalam satu balasan
lokal. Tinjauan cloud menyediakan kontrol ringkasan terpisah yang tidak
dicentang. Pengiriman biasa maupun melalui perangkat tertaut tidak
menyertakannya secara otomatis.

Pilih dan atur ulang alat opsional di **Settings → Sidebar** atau
**More → Customize sidebar**. Menu More standar hanya memuat alat yang
disembunyikan dan pilihan penyesuaian.

Buka Settings dengan `⌘,`. **General** menyimpan pintasan pengiriman pilihan,
instruksi balasan bawaan opsional, ukuran teks, lebar bacaan, perilaku saat
aplikasi dibuka, dan pengguliran mengikuti balasan langsung.
**Local models** menyediakan pencarian katalog server yang secara eksplisit
hanya menggunakan loopback; **Cloud models** mengelola jalur API opsional;
**Usage & limits** menunjukkan penggunaan yang benar-benar tercatat dan batas
permintaan lokal opsional. **Privacy & access** menghubungkan langsung ke izin
plugin, perangkat yang dipasangkan, dan jadwal, sedangkan **Data & backup**
menangani lokasi pustaka data dan pemulihan. Panel menu bar menawarkan aksi
cepat, ringkasan status model yang aman, penggunaan terbaru, pengaturan model
langsung saat penyiapan atau koneksi ulang diperlukan, serta kontrol untuk
menampilkan/menyembunyikan Desktop Chip. Pilih warna aksen di
**Settings → Appearance**, atau impor/ekspor berkas `.chiptheme` yang dibatasi
dan hanya berisi data, dengan pratinjau kontras terang/gelap. Di
**Menu bar & Chip**, pilih maskot Pixel klasik, Plush Chip bertubuh penuh,
atau impor hingga delapan gambar PNG/JPEG pribadi ke pustaka data lokal Anda.
Pilihan Pixel yang sudah ada tetap tersimpan. Gambar pribadi menggunakan
gerakan lembut dan penanda status.

<p align="center">
  <img src="../../../docs/images/desktop-chip-plush-preview.png" width="540" alt="Plush Chip bertubuh penuh asli dalam dua belas pose aktivitas" />
  <br /><sub>Status aktivitas Plush Chip dari perender native.</sub>
</p>

Atur **Sections → Projects → chat** di sidebar. Buat section, lalu buat atau
pindahkan proyek ke dalamnya; proyek tanpa section tetap berada di area
Sections. Percakapan mandiri dapat langsung menjadi bagian dari section.
Percakapan yang disematkan atau diarsipkan mendapat prioritas tampilan.
Menghapus section tidak pernah menghapus proyek, percakapan, draf, tautan
folder, maupun kebijakan izinnya.

<p align="center">
  <img src="../../../docs/images/stats-preview.png" width="720" alt="Chipmunk Stats menampilkan contoh jumlah permintaan, token, dan batas penggunaan bergulir opsional" />
  <br /><sub>Stats dalam mode gelap, dengan contoh penggunaan sintetis.</sub>
</p>

Stats menampilkan grafik aktivitas dalam rentang bergulir yang mudah diakses
untuk percobaan tercatat dan hasil yang selesai, bukan taksiran kuota akun
penyedia.

<p align="center">
  <img src="../../../docs/images/usage-activity-preview.png" width="620" alt="Grafik aktivitas penggunaan bergulir native yang menampilkan hasil selesai dan percobaan tercatat lainnya" />
  <br /><sub>Aktivitas penggunaan native yang sebenarnya dengan percobaan tercatat sintetis.</sub>
</p>

**Data &amp; backup → Optimize library storage** menampilkan pratinjau hasil
jadwal lama serta revisi artifact perantara yang memenuhi syarat. Setiap
kategori memerlukan konfirmasi tersendiri. Percakapan, artifact, berkas proyek,
kredensial, dan cadangan yang tersimpan di tempat lain tidak dihapus oleh fitur
ini.

<p align="center">
  <img src="../../../docs/images/storage-optimization-preview.png" width="690" alt="Tinjauan optimalisasi penyimpanan pustaka data native dengan hasil jadwal lama dan pilihan revisi artifact tertentu" />
  <br /><sub>Tinjauan penyimpanan lokal yang sebenarnya dengan rekaman sintetis sementara.</sub>
</p>

<p align="center">
  <img src="../../../docs/images/settings-preview.png" width="720" alt="Chipmunk Settings dengan pencarian dalam kategori ruang kerja, model, privasi, dan pustaka data" />
  <br /><sub>Settings: preferensi yang umum tersedia di satu tempat.</sub>
</p>

Lihat [panduan pengguna ruang kerja](../../../docs/User-guide.md#workspace)
untuk kontrol, pintasan, fitur individual, serta batasannya.

<p align="center">
  <img src="../../../docs/images/workspace-search-preview.png" width="650" alt="Pencarian ruang kerja lokal terpadu dengan hasil dokumen dan tugas sintetis" />
  <br /><sub>Pencarian ruang kerja berjalan secara privat dan tidak memanggil model.</sub>
</p>

**Catatan pribadi Chip:** preferensi lokal opsional yang ditulis pemilik untuk
setiap penyedia terpilih. Anda dapat meninjau/menyunting catatan tersebut dan
menyertakannya secara eksplisit dalam satu balasan Mac berikutnya. Tidak ada
pengambilan memori otomatis, pembagian lintas penyedia, atau pemberian izin ke
perangkat jarak jauh.

### Tinjauan tim MiniChips

Gunakan **Team review** di ruang MiniChips untuk memilih beberapa kontributor
independen dan, jika diinginkan, satu penyusun sintesis akhir terpisah.
Masing-masing menerima ringkasan yang sama tanpa dipengaruhi laporan
sebelumnya; penyusun sintesis lalu menggabungkan kontribusi yang selesai dan
mengidentifikasi perbedaan pendapat atau verifikasi yang masih diperlukan.
Tinjau rencana penerima sebelum mengirim, hentikan atau lanjutkan pekerjaan
yang belum selesai, dan simpan laporan tugas dengan atribusi di Artifacts.
Jalur HTTP lokal dapat menjalankan dua atau tiga permintaan independen secara
bersamaan berdasarkan pilihan eksplisit; server kompatibel dapat
mengantrekannya. Apple Intelligence menjalankan permintaan secara berurutan.
Kelompok permintaan yang belum lengkap tidak dijalankan ulang atau
disintesiskan secara otomatis. Percobaan ulang memverifikasi jalur dan profil
paralel semula.

Serah-terima berurutan biasa dan percakapan privat antarrekan tim tetap
tersedia. Pada tinjauan tim terstruktur, percobaan ulang mempertahankan profil
dan model giliran semula. Jika peran, instruksi, atau model yang telah ditetapkan
untuk rekan tim yang belum selesai berubah, pulihkan pilihan itu atau mulai
tinjauan baru. Serah-terima berurutan biasa dapat memakai profil/model saat ini
untuk pekerjaan yang belum selesai. Periksa atribusi laporan sebelum
membandingkan eksekusi.
[Panduan alur kerja MiniChips](../../../docs/User-guide.md#minichips).

<p align="center">
  <img src="../../../docs/images/minichips-plan-preview.png" width="720" alt="Ruang MiniChips dengan tiga rekan tim terpilih, rencana tinjauan independen, dan satu draf tugas" />
  <br /><sub>Rencana tinjauan MiniChips dengan teks tugas sintetis dan label model lokal.</sub>
</p>

### Pemrograman dengan bukti

Coba **Code** (⌘6) dari percakapan baru. **Create practice project…**
menawarkan dua tantangan Python kecil. Pilih **Count pages**, tinjau setiap
berkas di folder sementara, lalu pilih **Review guided repair**. Sebelas
rekaman yang dikelompokkan menjadi lima rekaman per halaman seharusnya
memerlukan tiga halaman. Periksa pengujian awal untuk melihat di mana kode
asli mengurangi satu halaman.

Untuk folder tepercaya milik Anda, buka **More → Code → Guided coding task**.

1. Pilih proyek, berkas yang sudah ada dan relevan, serta pemeriksaan bernama
   yang didukung.
2. Tinjau perintah persisnya dan setujui eksekusi awal.
3. Susun draf perubahan atau izinkan model lokal mengusulkan pengganti hanya
   berdasarkan snapshot kode sumber yang telah ditinjau dan cuplikan hasil
   pengujian yang sebenarnya.
4. Tinjau setiap diff. Untuk usulan Python yang memenuhi syarat,
   **Test a copy…** memungkinkan Anda menjalankan satu unittest yang dilindungi
   melalui worker terbatas yang telah dibundel sebelum menulis. Anda dapat
   kembali ke editor atau menerapkan perubahan secara eksplisit.
5. Setujui eksekusi verifikasi secara terpisah. Periksa status keluar yang
   sebenarnya dan apakah runner melaporkan pengujian yang telah dieksekusi.
   Tidak adanya pengujian yang cocok atau jumlah hasil yang belum terkonfirmasi
   bukan pemeriksaan bernama terverifikasi. Jika gagal, tersedia hingga tiga
   putaran perbaikan yang dikendalikan pemilik selama bukti mendukungnya.

**Save checkpoint… → Minimal JSON** mencatat jumlah berkas dan hasil yang
diamati tanpa perintah, jalur, log, tujuan, maupun teks proyek.
**Preview receipt…** menampilkan ringkasan yang sama yang dapat dibaca secara
offline oleh aplikasi pendamping iPhone. Ekspor tersebut mendeskripsikan
eksekusi masa lalu tanpa memberi wewenang menjalankan, menyunting, atau
memasangkan perangkat.

Pengaturan khusus Code memungkinkan Anda menyesuaikan ukuran huruf, pewarnaan
sintaks, area nomor baris, dan indentasi bawaan tanpa mengubah byte proyek.

<p align="center">
  <img src="../../../docs/images/code-settings-preview.png" width="380" alt="Pengaturan Code native dengan kontrol ukuran huruf, area nomor baris, sintaks, dan indentasi" />
  <br /><sub>Preferensi editor Code native yang diambil dengan kode sumber sintetis.</sub>
</p>

Ruang kerja Code native memiliki tab, pewarnaan sintaks kode sumber, serta
editor salinan kerja dengan nomor baris, Find, indentasi, dan undo/redo
native. Menyimpan salinan kerja membuka diff yang tepat; proyek tidak diubah
secara diam-diam. Guided task dapat meminta pengujian bernama yang ditinjau
secara eksplisit atau pengamatan Python terisolasi yang memenuhi syarat
sebelum mengusulkan perbaikan.

<p align="center">
  <img src="../../../docs/images/coding-workspace-preview.png" width="720" alt="Ruang kerja Chipmunk Code native yang menampilkan guided task, tab berkas, pewarnaan sintaks kode sumber, dan kontrol tinjauan eksplisit" />
  <br /><sub>Ruang kerja Code native yang sebenarnya, diambil menggunakan kode sumber sintetis sementara.</sub>
</p>

Code juga mendukung pembuatan eksklusif satu berkas kode sumber/teks yang sudah
ditinjau di dalam folder proyek yang ada, navigasi diagnostik yang dikenali,
serta pemulihan/undo multiberkas berbasis jurnal selama versi berkas tersimpan
masih sesuai.

Jurnal penyuntingan mendukung pemulihan versi persis dan undo perubahan yang
tersimpan. Pemulihan guided task menyimpan penyiapan tujuan/jalur/runner yang
telah diperiksa, bukti eksekusi terbatas, serta sidik jari berkas. Memulihkan
penyiapan tetap memerlukan tinjauan sumber dan pengujian awal yang baru.
Persetujuan sebelumnya tidak pernah digunakan ulang. **Plan** hanya meminta
kandidat yang sudah ditinjau, dengan pratinjau kode sumber secara eksplisit.
**Git history** menawarkan perbandingan commit/branch lokal hanya-baca dan
ringkasan untuk disalin yang dibatasi serta tidak memuat kode sumber.
**Working changes** secara terpisah mendukung unstage pada indeks saja yang
telah ditinjau serta undo persis yang tersimpan, tanpa mengubah berkas di disk.
**Project Search** menyediakan navigasi teks/simbol dengan versi yang tepat.

Tidak ada tindakan yang diterapkan atau dicoba ulang hanya karena diusulkan
oleh model. Runner pemeriksaan menggunakan perintah preset yang didukung,
bukan perintah shell buatan model yang bebas. Skrip proyek berjalan dengan
izin akun Anda; jalankan pemeriksaan hanya pada proyek tepercaya. Tinjau
sendiri perubahan serta hasil pengujiannya.

Pemeriksaan Gradle dan Maven membutuhkan JDK lokal yang kompatibel serta
runner yang dapat dijalankan atau project wrapper yang didukung. Pemeriksaan
Rust dan Go menggunakan pengaturan dependensi offline; pytest membutuhkan
runner yang terpasang dan konfigurasi akar eksplisit. Preset .NET VSTest dan
build-only membutuhkan manifest akar yang tidak ambigu dan dependensi yang
telah dipulihkan. Flag offline bukan sandbox jaringan; kode build dan
bootstrap wrapper tetap berjalan dengan izin akun Mac.

[Panduan pemrograman tugas nyata](../../../docs/Coding-real-task-guide.md) ·
[Peta jalan dan rencana benchmark saat ini](../../../docs/ROADMAP-delivery-audit.md) · [Fixture perbandingan pemrograman yang dapat direproduksi](../../../docs/Coding-comparison-fixtures.md)

### Code Subagents

Implementasi saat ini menambahkan **Subagents** di Code untuk tinjauan
terpandu atas snapshot kode sumber yang dipilih secara eksplisit (hingga enam
berkas, 48 KB). Pilih 2–6 peran peninjau yang berbeda, periksa kode sumber dan
jumlah panggilan yang diusulkan, lalu setujui tinjauan terbatas tersebut.
Setiap peran menerima konteks independen. Apple Intelligence berjalan
berurutan; pilih secara eksplisit gelombang dua atau tiga kontributor pada
jalur HTTP lokal yang kompatibel. Server dapat mengantrekan permintaan.
Sintesis opsional hanya berjalan jika semua kontributor yang diperlukan
berhasil. Hentikan tinjauan atau simpan hasil beratribusi di Artifacts.
Hingga 24 laporan dengan cakupan tertentu disimpan sebagai checkpoint lokal
dengan status selesai dan terputus, yang dapat diperiksa, diganti namanya,
dihapus, dan diekspor secara eksplisit ke Artifact; tidak ada eksekusi ulang
otomatis. Subagents tidak menjalankan pengujian, menyunting berkas, memanggil
alat, mengirim pesan, atau melakukan penulisan eksternal. Pengujian fixture
lokal serta satu tugas nyata peninjauan/sintesis Apple langsung di perangkat
memverifikasi panggilan independen dan serah-terima artifact. Temuan model
tetap memerlukan verifikasi manusia. Tinjauan paralel menyediakan aliran
terpisah dan checkpoint parsial yang tersimpan, bukan percobaan ulang otomatis
atau jaminan kecepatan. Ini bukan pemrograman otonom atau bukti kesetaraan
OpenCode/Grok.

## Pilihan model

| Sumber model | Penyiapan | Tempat inferensi berlangsung |
| --- | --- | --- |
| Apple Intelligence | Pilih Apple Intelligence pada pemilih model saat tersedia. | Model sistem Apple yang berjalan langsung di Mac |
| Model lokal yang kompatibel | Hubungkan server loopback kompatibel dengan OpenAI (misalnya oMLX, Ollama, atau LM Studio), lalu pilih model. | Server lokal pilihan Anda |
| OpenAI / Anthropic / Gemini / Grok API | Sediakan kunci API sendiri dan tinjau setiap usulan permintaan cloud. Secara opsional, simpan kunci di Mac ini melalui Keychain; hubungkan ulang secara eksplisit. | Penyedia eksternal terpilih; biaya mungkin berlaku |

Chipmunk memiliki alur kerja lokal oMLX/Qwen dan Apple langsung di perangkat
yang telah diverifikasi. Kompatibilitas server, model, dan alat bergantung
pada runtime pilihan Anda; tabel tersebut tidak menyatakan bahwa setiap model
atau konfigurasi telah dikualifikasi. Permintaan cloud bersifat opsional,
tanpa perpindahan otomatis dari inferensi lokal ke jalur berbayar.
Jalur teks Gemini dan Grok opsional serta alur penyimpanan kunci per penyedia
telah diverifikasi menggunakan transport sintetis lokal, bukan akun berbayar
aktif. Langganan percakapan tidak otomatis memberi akses API.

**Penggunaan model Apple langsung di perangkat:** Apple mendokumentasikan
[tidak adanya biaya inferensi per permintaan](https://www.apple.com/newsroom/2025/09/apples-foundation-models-framework-unlocks-new-intelligent-app-experiences/)
untuk model lokal, tanpa batas jumlah pesan foreground tetap yang
dipublikasikan. [Kondisi sistem dapat membatasi laju pekerjaan](https://developer.apple.com/videos/play/wwdc2026/8016/?time=977).
Jalur Apple bawaan Chipmunk tidak membutuhkan kunci API terpisah. Diperlukan
macOS 26 atau lebih baru, Mac yang memenuhi syarat, Apple Intelligence aktif,
dan aset bahasa yang siap. Ukuran konteks, dukungan bahasa, ketersediaan model,
sumber daya sistem, dan konkurensi tetap membatasi penggunaan. Ini bukan
konteks tanpa batas atau jaminan generasi yang tidak terputus, dan Chipmunk
tidak menggunakan jalur Private Cloud Compute milik Apple untuk fitur ini.

[Detail penyiapan model, kredensial, dan penagihan](../../../docs/User-guide.md#model-choices)

Buka **More → Stats** (atau `/stats`) untuk melihat jumlah permintaan yang
dicatat Chipmunk, penggunaan token yang sebenarnya saat dilaporkan penyedia,
serta batas permintaan dalam rentang bergulir yang dapat Anda pilih. Kuota
penyedia atau waktu pembaruan jatah yang tidak diketahui tetap tidak diketahui.
Mengubah batas aplikasi tidak mengubah langganan eksternal, tagihan, atau
batas dari penyedia mana pun.

## Plugin

Ekstensi menggunakan izin proyek dan koneksi layanan yang eksplisit.
Tindakan penulisan yang ditinjau memiliki izin terpisah dari pencarian dan
persetujuannya hanya berlaku sekali.

| Integrasi | Alur kerja yang tersedia |
| --- | --- |
| GitHub | Cari issue/PR dan tinjau diff; buat issue dan komentar pada issue/PR setelah ditinjau, melalui koneksi GitHub CLI yang diotorisasi. |
| Gmail | Cari utas; tinjau dan buat draf, atau konfirmasi secara eksplisit satu email dengan satu penerima melalui token manual yang diotorisasi. |
| Slack | Cari pesan yang diizinkan; tinjau dan kirim satu pesan mandiri ke channel yang sudah ada, tidak dibagikan, dan diikuti oleh Anda. |
| Linear | Cari issue; tinjau dan buat satu issue di tim yang diotorisasi. |
| Sentry | Cari kesalahan dalam organisasi; tinjau dan tambahkan komentar issue dalam organisasi yang terhubung. |
| Context7 | Cari dokumentasi dan contoh pustaka. |
| Brave Search | Ambil tautan dan cuplikan hasil web. |

Baca [tabel layanan dan panduan koneksi](../../../docs/User-guide.md#plugins)
sebelum mengatur akun. Setiap tindakan penulisan memerlukan izin tingkat
proyek secara eksplisit, token yang disediakan pemilik dengan izin penyedia
(atau login GitHub CLI yang diotorisasi), serta persetujuan tepat sekali
jalan. Chipmunk tidak meminta izin yang lebih luas secara otomatis. Koneksi
khusus pencarian tetap hanya-baca; Brave dan Context7 tidak memiliki tindakan
penulisan. Pengiriman massal, pesan DM/channel bersama Slack, perubahan API
bebas, pengiriman tinjauan PR, serta penulisan lain yang tidak terdokumentasi
tidak didukung. Kualifikasi akun penyedia yang aktif tetap terpisah.

Adapter native terpisah **Plugins → On this Mac · Calendar & Reminders**
mendukung otorisasi OS eksplisit, tinjauan agenda lokal terbatas, serta
pembuatan acara/pengingat yang disetujui satu per satu. Adapter tidak
menyunting atau menghapus item yang ada maupun membuat undangan. Akun
kalender yang dipilih dapat disinkronkan secara eksternal; izin OS dan
perilaku akun aktifnya masih perlu dikualifikasi. Lihat
[panduan agenda native](../../../docs/User-guide.md#native-calendar-and-reminders).

Untuk ekstensi sendiri, buka **Plugins → Manage custom plugins…** untuk
mendaftarkan server MCP HTTP loopback lokal, menemukan alat yang diumumkan
server, memeriksa deskriptor lengkap dan argumen JSON persis, lalu menyetujui
satu panggilan secara eksplisit. Jalur protokol lokal diverifikasi dengan
server echo sementara dan pengujian fixture. Ini bukan konektor jarak jauh
generik atau runner alat otomatis. Server kustom harus dijalankan oleh
pemiliknya; tindakan server sendiri dapat mengakses berkas atau jaringan
lain. Tidak ada header bebas atau pemanggilan alat otomatis.

## Data, privasi, dan izin

- Jalur lokal menggunakan host pilihan Anda dan pustaka data lokal.
  Permintaan cloud dan pencarian plugin mengungkapkan tujuan masing-masing
  secara eksplisit.
- Menautkan folder proyek tidak memberikan akses model tanpa batas. Tinjau
  isi berkas atau cuplikan terpilih sebelum mengirimkannya.
- Device Link terikat secara lokal. Akses dari jarak jauh membutuhkan
  koneksi privat Anda sendiri, sidik jari yang cocok, dan izin perangkat yang
  diberikan secara eksplisit.
- Pekerjaan terjadwal hanya berjalan saat Chipmunk terbuka dan Mac tersedia.
- Hasil model maupun alat tidak diperlakukan sebagai otorisasi atau bukti
  bahwa suatu tindakan telah selesai.

### Memindahkan artifact antarpustaka data (kualifikasi masih tertunda)

Gunakan menu opsi artifact untuk **Export portable artifact…**.
Ekspor judul, tipe, dan teks saat ini; Anda dapat menyertakan versi tersimpan
atau salinan bukti sumber secara opsional. Salinan `.chipartifact` terpisah
tidak dienkripsi, jadi tinjau kolom dan tujuan terpilih. Di Artifacts, pilih
**Transfer → Import portable artifact…**, tinjau pratinjau, dan impor sebagai
artifact baru yang tidak tertaut. Artifact yang ada tidak pernah ditimpa,
dan salinan tidak memuat akses proyek, pin, identitas lokal, atau kredensial
penyedia. Ekspor teks biasa tetap tersedia untuk editor umum.

Untuk kumpulan dokumen terkait, pilih **Transfer → Export artifact packet…**
dan centang secara eksplisit 2–20 artifact. Tinjau teks saat ini dan pilih
untuk menyertakan versi tersimpan, salinan catatan sumber, serta hubungan
antardokumen yang dicentang; ketiga opsi tambahan itu nonaktif secara bawaan.
`.chippacket` yang tidak dienkripsi (batas 16 MB) tidak memuat ID lokal asli,
tag, pin, izin proyek, ataupun kredensial. **Transfer → Import artifact packet…**
menampilkan pratinjau manifest dan membuat identitas artifact, revisi, dan
sumber yang sepenuhnya baru dan belum ditempatkan dalam kategori, dalam satu
transaksi. Hanya hubungan yang disertakan yang dipetakan ulang antara salinan
baru tersebut. Alur kerja ini masih menunggu kualifikasi akhir kandidat
gabungan.

### Mencadangkan dan memulihkan pustaka data

Gunakan **Settings → Data & backup → Back up** untuk mengekspor satu berkas
`.chipbackup` yang tidak dienkripsi. Pulihkan ke pustaka data terpisah; pilih
pustaka saat aplikasi dibuka dan tinjau jadwal yang dipulihkan dalam kondisi
dijeda sebelum mengaktifkannya. Simpan cadangan secara privat, jangan pernah
membagikannya sebagai lampiran laporan bug biasa.
[Petunjuk pencadangan, pemulihan, dan recovery](../../../docs/User-guide.md#back-up-and-restore-a-library).

## Status proyek

Chipmunk dikembangkan secara independen dan saat ini telah dikualifikasi
sebagai kandidat Mac lokal. Implementasinya mencakup komponen native Swift
dan prototipe Node/web asli yang dipertahankan. Tahap pengembangan terbaru
mencakup fixture pemrograman lokal nyata dengan keluaran pengujian sebenarnya
dan alur perbaikan terbatas. Tidak ada klaim keunggulan produk atau
kompatibilitas universal.

- [Catatan rilis pratinjau 1.0.0](../../../docs/Release-notes-1.0.0.md)
- [Catatan kemajuan dan verifikasi](../../../V1_PROGRESS.md)
- [Cakupan saat ini dan kualifikasi yang tersisa](../../../docs/Mac-roadmap-status.md)
- [Audit penyampaian peta jalan dan rencana benchmark kompetitif](../../../docs/ROADMAP-delivery-audit.md)
- [Panduan rilis dan rollback Mac](../../../docs/Mac-release.md)
- [Device Link](../../../docs/Workspace-Device-Link.md) · [Mac Link satu item](../../../docs/Mac-Link.md)
- [Catatan pengujian prototipe Node asli](../../../docs/User-guide.md#original-nodeweb-prototype)

Interoperabilitas perangkat fisik, pemeriksaan akun penyedia aktif,
aksesibilitas, dan distribusi yang lebih luas masih menjadi tahapan
kualifikasi yang belum selesai. Untuk temuan yang dapat direproduksi,
gunakan [templat laporan bug](../../../.github/ISSUE_TEMPLATE/bug_report.md).
Bersihkan log dari data sensitif; jangan pernah menyertakan kredensial,
percakapan privat, atau kode pemasangan perangkat.

## Mengapa saya memulai Chipmunk

Saya memulai Chipmunk setelah menjalankan model lokal di Mac Studio saya dan
mengaksesnya dari MacBook. Alur kerja itu memerlukan konfigurasi terpisah,
tunnel, dan CLI, sementara saya tidak dapat melanjutkan percakapan yang sama
di ponsel secara andal. Saya ingin satu tempat untuk pertanyaan sehari-hari,
bantuan pribadi, dan proyek tanpa harus mengatur ulang semuanya setiap kali.
Chipmunk merupakan upaya saya untuk menyatukan alat-alat tersebut dalam satu
ruang kerja.

## Atribusi pengembangan

Kontribusi Claude Code pada Chipmunk dibuat dengan model AI yang di-host
secara lokal oleh saya. Claude Code adalah alat yang digunakan untuk bekerja
dengan model tersebut.

Donghui Kim menentukan arah produk. Kontribusi AI diakui melalui kredit
rekan penulis hanya jika diminta secara eksplisit oleh Donghui. Kredit rekan
penulis tidak ditambahkan secara bawaan. Pengembangan dan verifikasi
didokumentasikan di [catatan kemajuan](../../../V1_PROGRESS.md).

## Lisensi

[MIT](../../../LICENSE)

<sub>Diterjemahkan dari commit sumber berbahasa Inggris <a href="https://github.com/ChipmunkLabs/chipmunk/commit/5d27b54">5d27b54</a>; dokumen berbahasa Inggris yang menjadi acuan resmi.</sub>
