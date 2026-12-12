import Foundation

struct WebPreviewInfo {
    let streamURL: URL
    let title: String?
    let duration: Double?
}

enum WebDownloadEngine {
    static func fetchPreviewInfo(urlString: String) -> Result<WebPreviewInfo, Error> {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = URL(string: trimmed),
              let scheme = parsed.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = parsed.host,
              !host.isEmpty else {
            return .failure(
                ToolError.invalidInput(
                    L10n.t(
                        "Cole um link válido começando com https:// ou http://.",
                        en: "Paste a valid link starting with https:// or http://.",
                        es: "Pega un enlace válido que comience con https:// o http://."
                    )
                )
            )
        }

        guard let ytdlp = ShellRunner.findExecutable(["yt-dlp"]) else {
            return .failure(ToolError.missingTool("yt-dlp", "brew install yt-dlp"))
        }

        let args = [
            "--no-playlist",
            "--no-warnings",
            "--dump-single-json",
            "-f", "b[height<=360][vcodec^=avc1][acodec!=none]/b[height<=480][vcodec^=avc1][acodec!=none]/b[height<=480][ext=mp4][acodec!=none]/b[height<=480]/b",
            "--", trimmed,
        ]

        let res = ShellRunner.run(executable: ytdlp, arguments: args, timeout: 35)
        guard res.status == 0 else {
            let detail = extractErrorLine(stderr: res.stderr, stdout: res.stdout)
            return .failure(ToolError.commandFailed(detail))
        }

        guard let jsonData = res.stdout.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
            return .failure(
                ToolError.commandFailed(
                    L10n.t(
                        "Não foi possível ler os dados do preview deste vídeo.",
                        en: "Could not read preview metadata for this video.",
                        es: "No se pudieron leer los datos de vista previa de este video."
                    )
                )
            )
        }

        var streamStr = obj["url"] as? String
        if (streamStr == nil || streamStr?.isEmpty == true),
           let reqFormats = obj["requested_formats"] as? [[String: Any]] {
            streamStr = reqFormats.compactMap { $0["url"] as? String }.first(where: { !$0.isEmpty })
        }

        guard let urlText = streamStr, let streamURL = URL(string: urlText) else {
            return .failure(
                ToolError.commandFailed(
                    L10n.t(
                        "Este site não forneceu um stream direto para preview. Você ainda pode informar os tempos X e Y manualmente.",
                        en: "This site did not provide a direct preview stream. You can still enter X and Y timestamps manually.",
                        es: "Este sitio no proporcionó un stream directo para vista previa. Aún puedes ingresar los tiempos X e Y manualmente."
                    )
                )
            )
        }

        let title = obj["title"] as? String
        let duration = obj["duration"] as? Double
        return .success(WebPreviewInfo(streamURL: streamURL, title: title, duration: duration))
    }

    static func download(
        urlString: String,
        destinationDir: URL,
        option: ToolOption,
        clipStart: String? = nil,
        clipEnd: String? = nil,
        progress: ((Double?, String) -> Void)?
    ) -> Result<URL, Error> {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = URL(string: trimmed),
              let scheme = parsed.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = parsed.host,
              !host.isEmpty else {
            return .failure(
                ToolError.invalidInput(
                    L10n.t(
                        "Cole um link válido começando com https:// ou http://.",
                        en: "Paste a valid link starting with https:// or http://.",
                        es: "Pega un enlace válido que comience con https:// o http://."
                    )
                )
            )
        }

        guard let ytdlp = ShellRunner.findExecutable(["yt-dlp"]) else {
            return .failure(ToolError.missingTool("yt-dlp", "brew install yt-dlp"))
        }

        let ffmpeg = ShellRunner.findExecutable(["ffmpeg"])
        if (option.id == "audio_mp3" || option.id == "audio_m4a") && ffmpeg == nil {
            return .failure(ToolError.missingTool("ffmpeg", "brew install ffmpeg"))
        }

        let startTrim = (clipStart ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let endTrim = (clipEnd ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let hasClip = !startTrim.isEmpty || !endTrim.isEmpty

        var parsedStartSec: Double? = nil
        var parsedEndSec: Double? = nil
        if !startTrim.isEmpty {
            guard let s = parseTimestampSeconds(startTrim) else {
                return .failure(
                    ToolError.invalidInput(
                        L10n.t(
                            "Tempo inicial (X) inválido. Use HH:MM:SS ou MM:SS (ex.: 01:15:30).",
                            en: "Invalid start time (X). Use HH:MM:SS or MM:SS (e.g., 01:15:30).",
                            es: "Tiempo inicial (X) inválido. Usa HH:MM:SS o MM:SS (ej.: 01:15:30)."
                        )
                    )
                )
            }
            parsedStartSec = s
        }
        if !endTrim.isEmpty {
            guard let e = parseTimestampSeconds(endTrim) else {
                return .failure(
                    ToolError.invalidInput(
                        L10n.t(
                            "Tempo final (Y) inválido. Use HH:MM:SS ou MM:SS (ex.: 01:45:00).",
                            en: "Invalid end time (Y). Use HH:MM:SS or MM:SS (e.g., 01:45:00).",
                            es: "Tiempo final (Y) inválido. Usa HH:MM:SS o MM:SS (ej.: 01:45:00)."
                        )
                    )
                )
            }
            parsedEndSec = e
        }
        if let s = parsedStartSec, let e = parsedEndSec, s >= e {
            return .failure(
                ToolError.invalidInput(
                    L10n.t(
                        "O tempo inicial (X) deve ser menor que o tempo final (Y).",
                        en: "Start time (X) must be earlier than end time (Y).",
                        es: "El tiempo inicial (X) debe ser menor que el tiempo final (Y)."
                    )
                )
            )
        }
        if hasClip && ffmpeg == nil {
            return .failure(ToolError.missingTool("ffmpeg", "brew install ffmpeg"))
        }

        let targetDir = destinationDir.standardizedFileURL
        do {
            try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
        } catch {
            return .failure(error)
        }

        let markerURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("sotao57-ytdlp-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: markerURL) }

        let outputTemplate: String
        if hasClip {
            let sTag = formatTimestampFilename(parsedStartSec ?? 0)
            let eTag = parsedEndSec.map(formatTimestampFilename) ?? "end"
            outputTemplate = "%(title).70s_\(sTag)-\(eTag).%(ext)s"
        } else {
            outputTemplate = "%(title).80s.%(ext)s"
        }

        var args = [
            "--newline",
            "--progress",
            "--no-playlist",
            "--no-part",
            "--windows-filenames",
            "--print-to-file", "after_move:filepath", markerURL.path,
            "-P", targetDir.path,
            "-o", outputTemplate,
        ]

        if hasClip {
            let sSpec = parsedStartSec.map(formatTimestampColon) ?? "0:00:00"
            let eSpec = parsedEndSec.map(formatTimestampColon) ?? "inf"
            args += ["--download-sections", "*\(sSpec)-\(eSpec)", "--force-keyframes-at-cuts"]
        }

        if let ffmpegPath = ffmpeg {
            let binDir = URL(fileURLWithPath: ffmpegPath).deletingLastPathComponent().path
            args += ["--ffmpeg-location", binDir]
        }

        switch option.id {
        case "mp4_best":
            args += [
                "-f", "bv*[ext=mp4]+ba[ext=m4a]/bv*+ba/b[ext=mp4]/b",
                "--merge-output-format", "mp4",
            ]
        case "mp4_1080":
            args += [
                "-f", "bv*[height<=1080][ext=mp4]+ba[ext=m4a]/bv*[height<=1080]+ba/b[height<=1080]/b",
                "--merge-output-format", "mp4",
            ]
        case "mp4_720":
            args += [
                "-f", "bv*[height<=720][ext=mp4]+ba[ext=m4a]/bv*[height<=720]+ba/b[height<=720]/b",
                "--merge-output-format", "mp4",
            ]
        case "audio_mp3":
            args += ["-x", "--audio-format", "mp3", "--audio-quality", "192K"]
        case "audio_m4a":
            args += ["-x", "--audio-format", "m4a", "--audio-quality", "0"]
        default:
            return .failure(ToolError.invalidInput("Formato inválido: \(option.id)"))
        }

        args += ["--", trimmed]

        progress?(
            0.05,
            L10n.t(
                "Conectando e analisando o link…",
                en: "Connecting and analyzing link…",
                es: "Conectando y analizando enlace…"
            )
        )

        let clipDurationSec: Double? = {
            if let e = parsedEndSec {
                return max(1.0, e - (parsedStartSec ?? 0.0))
            }
            return nil
        }()

        let res = ShellRunner.runStreaming(
            executable: ytdlp,
            arguments: args,
            timeout: 1200
        ) { line in
            if let pct = parsePercentage(from: line) {
                let capped = min(max(pct, 0.0), 0.94)
                let percentInt = Int((pct * 100.0).rounded())
                progress?(
                    capped,
                    L10n.t(
                        "Baixando… \(percentInt)%",
                        en: "Downloading… \(percentInt)%",
                        es: "Descargando… \(percentInt)%"
                    )
                )
            } else if let totalSec = clipDurationSec, let curSec = parseFFmpegTime(from: line) {
                let pct = min(max(curSec / totalSec, 0.05), 0.94)
                let percentInt = Int((pct * 100.0).rounded())
                progress?(
                    pct,
                    L10n.t(
                        "Baixando trecho… \(percentInt)%",
                        en: "Downloading clip… \(percentInt)%",
                        es: "Descargando tramo… \(percentInt)%"
                    )
                )
            } else if line.contains("[Merger]") || line.contains("[ExtractAudio]") || line.contains("[Fixup") {
                progress?(
                    0.96,
                    L10n.t(
                        "Convertendo e finalizando arquivo…",
                        en: "Converting and finalizing file…",
                        es: "Convirtiendo y finalizando archivo…"
                    )
                )
            }
        }

        guard res.status == 0 else {
            let detail = extractErrorLine(stderr: res.stderr, stdout: res.stdout)
            return .failure(ToolError.commandFailed(detail))
        }

        if let content = try? String(contentsOf: markerURL, encoding: .utf8) {
            let paths = content
                .split(whereSeparator: \.isNewline)
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if let savedPath = paths.last, FileManager.default.fileExists(atPath: savedPath) {
                return .success(URL(fileURLWithPath: savedPath))
            }
        }

        return .failure(
            ToolError.commandFailed(
                L10n.t(
                    "Download concluído, mas não foi possível localizar o arquivo salvo.",
                    en: "Download finished, but the saved file could not be located.",
                    es: "Descarga finalizada, pero no se pudo encontrar el archivo guardado."
                )
            )
        )
    }

    static func formatTimestampColon(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return String(format: "%02d:%02d:%02d", h, m, s)
    }

    private static func formatTimestampFilename(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return String(format: "%02dh%02dm%02ds", h, m, s)
    }

    static func parseTimestampSeconds(_ raw: String) -> Double? {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        let parts = cleaned.split(separator: ":").map(String.init)
        switch parts.count {
        case 1:
            guard let val = Double(parts[0]), val >= 0 else { return nil }
            return val
        case 2:
            guard let m = Double(parts[0]), let s = Double(parts[1]), m >= 0, s >= 0, s < 60 else { return nil }
            return m * 60 + s
        case 3:
            guard let h = Double(parts[0]), let m = Double(parts[1]), let s = Double(parts[2]),
                  h >= 0, m >= 0, m < 60, s >= 0, s < 60 else { return nil }
            return h * 3600 + m * 60 + s
        default:
            return nil
        }
    }

    private static func parseFFmpegTime(from line: String) -> Double? {
        guard let range = line.range(of: "time=") else { return nil }
        let rest = line[range.upperBound...]
        let token = String(rest.prefix(while: { !$0.isWhitespace }))
        return parseTimestampSeconds(token)
    }

    private static func parsePercentage(from line: String) -> Double? {
        guard line.contains("[download]"), line.contains("%") else { return nil }
        for token in line.split(whereSeparator: { $0 == " " || $0 == "\t" }) {
            let s = String(token)
            if s.hasSuffix("%") {
                let numStr = String(s.dropLast())
                if let val = Double(numStr), val >= 0.0, val <= 100.0 {
                    return val / 100.0
                }
            }
        }
        return nil
    }

    private static func extractErrorLine(stderr: String, stdout: String) -> String {
        let lines = (stderr + "\n" + stdout)
            .split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        if let errLine = lines.last(where: { $0.hasPrefix("ERROR:") }) {
            return String(errLine.dropFirst("ERROR:".count)).trimmingCharacters(in: .whitespaces)
        }
        return lines.last ?? L10n.t(
            "Falha ao baixar mídia deste link.",
            en: "Failed to download media from this link.",
            es: "Error al descargar multimedia de este enlace."
        )
    }
}
