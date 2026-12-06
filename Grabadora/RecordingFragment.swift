import AVFoundation

struct RecordingFragment {
    let file: URL
    let duration: CMTime
    let hasAudio: Bool

    static func open(_ file: URL) async -> RecordingFragment? {
        let asset = AVURLAsset(url: file)
        guard let videos = try? await asset.loadTracks(withMediaType: .video), !videos.isEmpty,
              let duration = try? await asset.load(.duration), duration.isNumeric,
              duration.seconds > 0 else { return nil }
        let audio = try? await asset.loadTracks(withMediaType: .audio)
        return RecordingFragment(file: file, duration: duration, hasAudio: audio?.isEmpty == false)
    }

    static func save(_ fragments: [RecordingFragment], staging: URL, to destination: URL) async throws {
        let fm = FileManager.default
        guard let first = fragments.first else { throw AssemblyError.noVideo }
        if fragments.count == 1 {
            try fm.moveItem(at: first.file, to: destination)
            return
        }

        let composition = AVMutableComposition()
        var position = CMTime.zero
        for fragment in fragments {
            let asset = AVURLAsset(url: fragment.file)
            try await composition.insertTimeRange(CMTimeRange(start: .zero, duration: fragment.duration),
                                                  of: asset, at: position)
            position = position + fragment.duration
        }

        let temporary = staging.appendingPathComponent("Video final.mp4")
        for preset in [AVAssetExportPresetPassthrough, AVAssetExportPresetHighestQuality] {
            guard let export = AVAssetExportSession(asset: composition, presetName: preset),
                  export.supportedFileTypes.contains(.mp4) else { continue }
            do {
                try await export.export(to: temporary, as: .mp4)
                guard let result = await open(temporary),
                      abs(result.duration.seconds - position.seconds) < 0.25,
                      result.hasAudio || !fragments.contains(where: \.hasAudio) else {
                    throw AssemblyError.export
                }
            } catch {
                try? fm.removeItem(at: temporary)
                if preset == AVAssetExportPresetHighestQuality { throw error }
                continue
            }
            try fm.moveItem(at: temporary, to: destination)
            return
        }
        throw AssemblyError.export
    }

    private enum AssemblyError: LocalizedError {
        case noVideo, export

        var errorDescription: String? {
            switch self {
            case .noVideo: "No se llegó a guardar video en esta sesión."
            case .export: "No se pudo unir los fragmentos de video en un MP4."
            }
        }
    }
}
