# ORACLE — AI Game Assistant

Satu file Luau. Paste ke executor, jalan.

```
oracle.luau     <- satu-satunya file yang dibutuhkan
```

## Cara pakai

1. Copy seluruh isi `oracle.luau`.
2. Paste ke executor (Synapse / Solara / Wave / Krnl / Fluxus — apa pun yang punya `request` atau `http_request`).
3. Execute. Window muncul di tengah layar.

Tidak butuh Rojo, tidak butuh `require` eksternal, tidak butuh file kedua.

## Konfigurasi

Semua di tabel `CONFIG` paling atas file.

| Field | Default | Keterangan |
|---|---|---|
| `api.baseUrl` | `https://api.cent-ai.dev/v1` | base URL OpenAI-compatible |
| `api.key` | `cai_L5J...` | API key, bisa diganti runtime lewat `/key <value>` |
| `api.model` | `deepseek-v4.1-flash-uncensored` | model, ganti lewat `/model <name>` |
| `api.maxRetries` | `2` | retry otomatis dengan backoff 1.5s / 4.0s |
| `agent.maxSteps` | `30` | batas putaran observe → decide → act |
| `agent.maxActionsPerStep` | `8` | batas aksi per jawaban model |
| `controller.maxWalkStuds` | `260` | tolak `walk_to` yang lebih jauh dari ini |
| `controller.allowedRoots` | `ReplicatedStorage`, `Workspace` | remote di luar root ini ditolak |
| `ui.windowWidth/Height` | `470 / 640` | ukuran awal window |

## Perintah

| Perintah | Efek |
|---|---|
| `/help` | daftar perintah |
| `/scan` | snapshot lokal: posisi, hp, tools, stats, teks GUI |
| `/remotes` | semua RemoteEvent / RemoteFunction di ReplicatedStorage |
| `/run <tujuan>` | jalankan agent loop dengan tujuan bebas |
| `/auto` | agent loop "selesaikan game ini" |
| `/stop` | batalkan run |
| `/clear` | hapus transkrip + history |
| `/key <value>` | ganti API key untuk sesi ini |
| `/model <name>` | ganti model untuk sesi ini |

Teks biasa yang mengandung kata tugas (`otomatis`, `analisis`, `selesaikan`, `jelaskan`,
`remote`, `strategi`, `misi`, …) masuk agent loop penuh. Pertanyaan biasa dijawab
dalam satu panggilan model.

## Action vocabulary

Model hanya bisa bertindak lewat daftar ini. Semuanya dijalankan sebagai pemain lokal
dengan API Roblox biasa.

| op | Efek |
|---|---|
| `walk_to` | `Humanoid:MoveTo`, timeout, tolak jarak > 260 studs |
| `move_dir` | `Humanoid:Move` ke arah dunia selama N detik |
| `jump` | `Humanoid.Jump = true` |
| `look_at` | arahkan `Camera.CFrame` |
| `equip` | `Humanoid:EquipTool` dari Backpack (exact lalu substring match) |
| `activate_tool` | `Tool:Activate()` |
| `fire` | `RemoteEvent:FireServer` — path harus ada di klien + lolos allowlist |
| `invoke` | `RemoteFunction:InvokeServer` dengan timeout |
| `wait` | tunggu di tempat, maksimal 8 detik |
| `stop` | hentikan run |

## Cara agent loop bekerja

```
observe  -> Scanner.observe() + Logs.excerpt()
decide   -> Api.chat(Prompt.build(history, observation, log))
           model balas JSON: { say, analysis, actions[], continue, ask }
act      -> Controller.execute() satu per satu, status tampil di UI
record   -> hasil tiap aksi masuk history sebagai EXECUTION RESULT
repeat   -> kalau `continue: true` dan belum di-stop
```

Pengaman loop: `maxSteps`, `maxActionsPerStep`, deteksi daftar aksi identik berulang
(2x berturut-turut → stop), `maxConsecutiveFailures` untuk error API.

## Batasan yang jujur

- **HTTP cuma bisa lewat library executor.** Roblox client tidak punya `HttpService`.
  Script mendeteksi `request`, `http_request`, `syn.request`, `fluxus.request`,
  `krnl.request`, lalu `HttpService:RequestAsync` sebagai fallback. Kalau tidak ada
  satu pun, status bar akan bilang `http: unavailable`.
- **Streaming tidak didukung.** Baik executor maupun `HttpService` tidak punya
  streaming response. Script memakai `MaxVisibleGraphemes` untuk efek ketik halus
  setelah respons utuh diterima — bukan SSE.
- **Log server tidak bisa dibaca dari klien.** `LogService.MessageOut` dan
  `GetLogHistory` di-pcall dan hanya mengembalikan apa yang memang terlihat klien.
- **Analisis hanya dari Instance yang tereplikasi.** Nama, class, attribute, tag,
  teks GUI, leaderstats, posisi, health. Kalau sesuatu tidak ada di klien, model
  tidak tahu dan akan mengatakannya.
- **Tidak ada exploit.** Tidak ada hook, tidak ada memory write, tidak ada bypass.
  Remote di luar `allowedRoots` atau di `blockedPrefixes` ditolak controller.

## Troubleshooting

| Gejala | Penyebab |
|---|---|
| `http: unavailable` | executor tidak expose `request` / `http_request` |
| `authentication failed` | key salah atau habis |
| model balas teks bukan JSON | schema dipaksa di system prompt; script tetap menampilkan teksnya dan berhenti |
| aksi `FAILED` terus | cek `/scan` dan `/remotes`, path atau koordinat salah |
| window hilang | klik kanan / restart: jalankan ulang script |
| game pakai BlurEffect sendiri | `ORACLEBlur` ditambahkan di Lighting, matikan kalau mengganggu |

## Verifikasi

- `luau-compile oracle.luau` — lolos, tanpa error sintaks.
- `luau-analyze oracle.luau` — hanya `Unknown global` untuk global Roblox (normal di luar studio).
- Encoder/decoder JSON, `extractJson`, dan planner loop sudah dites terpisah di Luau
  interpreter (roundtrip, trailing comma, brace dalam string, prose fallback,
  stuck detector, API failure path).
- UI dan API call belum diuji di Studio/executor — bagian yang tidak bisa diverifikasi
  dari lingkungan ini.
