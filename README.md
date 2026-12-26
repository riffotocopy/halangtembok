# Balapan Tembok

Game papan giliran untuk 2 sampai 6 pemain. Sampai ke baris FINISH lebih dulu, atau pasang tembok untuk memperlambat lawan.

Main: buka halaman GitHub Pages repo ini. Pilih "Buat room", kirim kodenya ke teman atau pasangan, lalu dia memilih "Gabung".

- Waktu tiap giliran 20 detik, setelah itu bot memainkan giliran.
- "Cari lawan online" mengisi slot kosong dengan bot setelah 40 detik.
- Pemain yang terputus lebih dari 1 menit dianggap kalah.

Koneksi antar pemain memakai PeerJS (peer-to-peer), jadi tidak butuh server sendiri. Pembuat room harus tetap membuka halamannya.
- Kalau halaman pemain yang gabung termuat ulang, tombol "Kembali ke game tadi" memasukkannya lagi (dalam 1 menit).
- Poin hanya berubah kalau ada lawan manusia.
- Tombol gaya (😎 💃 🐢 👋 🤭) buat memancing lawan, jeda 3 detik. Bot kadang membalas.
