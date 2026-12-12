# SOTAO57 macOS Tools

Suíte utilitária nativa para macOS (SwiftUI + Apple Vision + PDFKit + `ImageIO`) para converter ficheiros, baixar vídeos/áudios públicos da Web, executar OCR pesquisável em PDFs e desbloquear PDFs protegidos — **sem assinaturas**, com interface **sempre clara** e adaptação automática ao **idioma do sistema** (Português, English e Español).

Desenvolvido por **Fernando Amorim (SOTAO57)** sob a **Licença MIT**.

---

## Módulos incluídos (v1.2.4)

1. **Áudio** — `.mp3` (192 kbps ID3v2.3), `.m4a` (AAC Apple), `.opus` (Opus 48 kHz mono para WhatsApp Web / mensageiros), `.ogg`, `.wav` (PCM 16-bit), `.flac`
2. **Vídeo** — `.mp4` (H.264 + AAC com escolha de qualidade Padrão/Compacto), `.mov`, `.mkv`, `.webm`, `.gif` animado, e **Extrair Áudio (`.mp3`)**
3. **Download Web (`yt-dlp`)** — cola o link público (YouTube, TikTok, LinkedIn, Instagram, X, Vimeo e centenas de outros sites), carrega um **preview leve com áudio** na coluna principal com **avanço/recuo rápido (`-5m`, `-15s`, `+15s`, `+5m`)**, marca pontos **Início (X)** (`⌘[`) e **Fim (Y)** (`⌘]`) com cálculo de duração e validação inline, e baixa **apenas o trecho desejado** (ou o vídeo/áudio completo em MP4 / `.mp3` / `.m4a`) com barra de progresso ao vivo e escolha da pasta de destino
4. **Texto & Documentos** — `.docx`, `.pdf`, `.txt`, `.rtf`, `.html`, `.md`, `.odt`
5. **Planilhas** — `.xlsx`, `.csv`, `.tsv`, `.json`, `.ods`, `.pdf`
6. **Imagens** — `.png`, `.jpg`, `.webp`, `.heic`, `.tiff`, `.pdf`
7. **PDF · OCR & Desbloqueio**
   - **OCR em PDF (`-ocr.pdf`):** reconhece texto em PDFs escaneados via **Apple Vision Neural Engine** e grava uma camada de texto invisível e selecionável sobre as páginas originais.
   - **Imagem(ns) → PDF com OCR (`-ocr.pdf`):** converte PNG/JPG/HEIC/TIFF/WebP diretamente num único PDF pesquisável.
   - **Extrair texto OCR (`.txt`):** extrai o texto reconhecido de PDFs escaneados ou imagens para UTF-8.
   - **Desbloquear PDF (`-desbloqueado.pdf` / `-unlocked.pdf`):** remove restrições de edição/impressão/cópia **sem exigir senha** (estilo iLovePDF, via `qpdf`, `gs` e fallback vetorial Quartz/CoreGraphics), mantendo o campo de senha opcional para PDFs com senha de abertura.
   - **Juntar PDFs (`-unido.pdf` / `-merged.pdf`):** combina vários PDFs num só.
   - **Comprimir PDF (`-comprimido.pdf` / `-compressed.pdf`):** reduz o tamanho do ficheiro para partilha rápida.

8. **Evidência Web · Página → PDF + TXT** — motor `WKWebView` nativo (sem Chrome nem dependências), no mesmo formato da extensão [Censo · Evidência](https://github.com/fplamorim/censo-evidencia):
   - **PDF A4** com texto selecionável (vetorial), rodapé APA em todas as páginas (`Retrieved … · Record … · Page n of N · from URL`) e quebras de página que não cortam linhas.
   - **TXT** com metadados (título, `og:title`, data, autor, canonical, idioma), `MAIN TEXT`, `PAGE TEXT`, `LINKS` e SHA-256 do PDF; **manifesto CSV** com hashes de PDF e TXT.
   - **Três modos:** um URL; lista `ID | URL`; **spider** (URL inicial + níveis abaixo + máx. de páginas, ficando no mesmo site/secção). Lista e spider gravam numa **pasta própria** (`site_AAAA-MM-DD_HHhMM/`) com manifesto e relatório.
   - **Idioma da página** à escolha (Accept-Language + `navigator.language`), **login** feito pelo utilizador numa janela do app (sessão persistente; não lê o Chrome) e **limitador de velocidade**: pausa aleatória entre páginas (min–max), pausa longa a cada 10, respeito pelo `robots.txt` (incl. `Crawl-delay`), recuo em HTTP 429/503 e paragem se o site começar a recusar ou pedir verificação anti-robô. Não contorna CAPTCHAs nem disfarça o cliente.
   - CLI de teste: `SOTAO57macOSTools --web-evidence <single|batch|spider> <url|ficheiro> <pasta> [idioma] [níveis] [máx_págs] [pausa_min] [pausa_max]`.

---

## Assistente guiado, idioma e atualizações manuais

- **Assistente de Dependências (na primeira abertura e no botão *Dependências*):** verifica o Homebrew e os motores opcionais (`ffmpeg`, `yt-dlp`, `pandoc`, `qpdf`, `ghostscript`, `webp`, `libreoffice`), solicita autorização nativa ao macOS (com janela de senha quando necessário), exibe barras de progresso durante a instalação e reinicia o app ao concluir.
- **Checador Manual de Updates:** botão **Atualizações** na barra superior para consultar [GitHub Releases](https://github.com/fplamorim/sotao57-macos-tools/releases) somente quando clicado — nunca verifica nem instala atualizações automaticamente.
- **Idioma automático do sistema:** segue automaticamente o idioma principal do macOS (Português, English ou Español).
- **Tema claro fixo:** interface sempre em modo claro (Aqua/Light) para leitura consistente.

---

## Instalação rápida noutros Macs (`.dmg`)

1. Descarregue `SOTAO57-macOS-Tools-v1.2.4.dmg` em [GitHub Releases](https://github.com/fplamorim/sotao57-macos-tools/releases).
2. Abra o `.dmg` e execute **Instalar SOTAO57 macOS Tools.app** (instalador guiado estilo Office em 5 passos: verificação do sistema, licença MIT, remoção automática de versões anteriores e cópia para `/Applications`, motores opcionais via Homebrew, e desmontagem/limpeza do `.dmg`).
3. O app e o instalador são assinados com o certificado local `SOTAO57 Local Developer` (em outros Macs sem o certificado no Keychain, use clique com botão direito → **Abrir** ou **Definições do Sistema → Privacidade e Segurança → Abrir mesmo assim**).
4. Se preferir instalar os motores opcionais manualmente via Terminal, execute `brew install ffmpeg yt-dlp pandoc qpdf ghostscript webp` e opcionalmente `brew install --cask libreoffice`.

---

## Compilar a partir do código-fonte

Requer Xcode Command Line Tools (`xcode-select --install`) no macOS 13+:

```bash
./scripts/build.sh
./scripts/build_dmg.sh
```

- `scripts/build.sh` compila o binário Universal (`arm64` + `x86_64`) em `/Applications/SOTAO57 macOS Tools.app` e assina com `SOTAO57 Local Developer`.
- `scripts/build_dmg.sh` gera o instalador portátil em `dist/SOTAO57-macOS-Tools-v1.2.4.dmg` com `Instalar SOTAO57 macOS Tools.app`.

---

## Licença

MIT — veja [LICENSE](LICENSE). Copyright © 2026 Fernando Amorim (SOTAO57).
