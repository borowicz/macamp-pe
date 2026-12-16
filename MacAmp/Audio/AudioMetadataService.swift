import Foundation
import CoreGraphics
import AppKit
import AVFoundation
import AudioToolbox

// MARK: - Audio Metadata Service
public class AudioMetadataService {
    public static let shared = AudioMetadataService()
    
    private init() {}
    
    // MARK: - Public Read API
    
    /// Fully reads audio stream specifications, ID3v1, ID3v2, and embedded cover art for a track URL.
    public func readMetadata(from url: URL) async -> AudioFileMetadata {
        var metadata = AudioFileMetadata(url: url)
        
        let isSecurityScoped = url.startAccessingSecurityScopedResource()
        defer {
            if isSecurityScoped {
                url.stopAccessingSecurityScopedResource()
            }
        }
        
        // 1. Check file size & permissions
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) {
            metadata.techInfo.fileSize = (attrs[.size] as? Int64) ?? 0
            if let posix = attrs[.posixPermissions] as? NSNumber {
                let perms = posix.intValue
                if (perms & 0o200) == 0 { // no write permission
                    metadata.isReadOnly = true
                }
            }
        }
        
        // 2. Read technical stream properties (AudioToolbox / CoreAudio)
        await readTechnicalAudioInfo(from: url, into: &metadata.techInfo)
        
        // 3. Read ID3v1 tag from last 128 bytes of file (for MP3)
        readID3v1(from: url, into: &metadata.id3v1)
        
        // 4. Read ID3v2 & AVMetadata (TIT2, TPE1, APIC/Cover, etc.)
        let items = await MetadataValues.load(from: AVURLAsset(url: url))
        readAVAndID3v2Metadata(items, into: &metadata.id3v2, artwork: &metadata.artwork)
        
        // 5. If ID3v1 is empty but ID3v2 exists, populate ID3v1 draft values so user can easily toggle on
        if !metadata.id3v1.hasTag && metadata.id3v2.hasTag {
            metadata.id3v1.title = String(metadata.id3v2.title.prefix(30))
            metadata.id3v1.artist = String(metadata.id3v2.artist.prefix(30))
            metadata.id3v1.album = String(metadata.id3v2.album.prefix(30))
            metadata.id3v1.year = String(metadata.id3v2.year.prefix(4))
            metadata.id3v1.comment = String(metadata.id3v2.comment.prefix(28))
            let tStr = metadata.id3v2.trackNumber.components(separatedBy: "/").first ?? ""
            if let t = UInt8(tStr) { metadata.id3v1.trackNumber = t }
            metadata.id3v1.genreIndex = ID3Genre.index(for: metadata.id3v2.genre)
        }
        
        // 5b. ID3v1 fields that are only "?" placeholders: offer the ID3v2 text, so Update writes it back in CP1251
        if metadata.id3v1.hasTag && metadata.id3v2.hasTag {
            func repaired(_ v1: String, _ v2: String) -> String {
                ID3v1Tag.isPlaceholder(v1) && !v2.isEmpty ? String(v2.prefix(30)) : v1
            }
            metadata.id3v1.title = repaired(metadata.id3v1.title, metadata.id3v2.title)
            metadata.id3v1.artist = repaired(metadata.id3v1.artist, metadata.id3v2.artist)
            metadata.id3v1.album = repaired(metadata.id3v1.album, metadata.id3v2.album)
            metadata.id3v1.comment = ID3v1Tag.isPlaceholder(metadata.id3v1.comment) && !metadata.id3v2.comment.isEmpty
                ? String(metadata.id3v2.comment.prefix(28)) : metadata.id3v1.comment
        }
        
        // 6. If ID3v2 is empty but ID3v1 exists, populate ID3v2
        if !metadata.id3v2.hasTag && metadata.id3v1.hasTag {
            metadata.id3v2.title = metadata.id3v1.title
            metadata.id3v2.artist = metadata.id3v1.artist
            metadata.id3v2.album = metadata.id3v1.album
            metadata.id3v2.year = metadata.id3v1.year
            metadata.id3v2.comment = metadata.id3v1.comment
            if metadata.id3v1.trackNumber > 0 { metadata.id3v2.trackNumber = "\(metadata.id3v1.trackNumber)" }
            if metadata.id3v1.genreIndex < ID3Genre.allGenres.count {
                metadata.id3v2.genre = ID3Genre.name(for: metadata.id3v1.genreIndex)
            }
        }
        
        // 7. Fallback title if both tags are absent
        if metadata.id3v2.title.isEmpty && metadata.id3v1.title.isEmpty {
            metadata.id3v2.title = url.deletingPathExtension().lastPathComponent
        }
        
        return metadata
    }
    
    // MARK: - Public Write API
    
    /// Writes updated metadata only while the caller holds a readWrite ResourceAccessManager lease.
    public func writeMetadata(_ metadata: AudioFileMetadata, to url: URL, using lease: ScopedAccessLease) throws {
        guard lease.authorizesWrite(to: url) else {
            throw ResourceAccessError.writeAccessRequired(url.lastPathComponent)
        }

        guard FileManager.default.isWritableFile(atPath: url.path) else {
            throw NSError(domain: "MacAmp.AudioMetadataService", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "File is read-only or permission denied: \(url.lastPathComponent)"
            ])
        }
        
        let ext = url.pathExtension.lowercased()
        if ext == "mp3" {
            try writeMP3Tags(metadata, to: url)
        } else {
            // For non-MP3 files (M4A/AAC, FLAC), we update ID3v1/ID3v2 tags via temporary copy or standard tags
            try writeNonMP3Metadata(metadata, to: url)
        }
    }
    
    // MARK: - Internal Technical Stream Extraction
    
    private func readTechnicalAudioInfo(from url: URL, into tech: inout AudioTechnicalInfo) async {
        var fileID: AudioFileID?
        let openStatus = AudioFileOpenURL(url as CFURL, .readPermission, 0, &fileID)
        if openStatus == noErr, let fileID = fileID {
            defer { AudioFileClose(fileID) }
            
            // Format & Stream description
            var asbd = AudioStreamBasicDescription()
            var asbdSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            if AudioFileGetProperty(fileID, kAudioFilePropertyDataFormat, &asbdSize, &asbd) == noErr {
                tech.sampleRate = asbd.mSampleRate
                tech.channels = Int(asbd.mChannelsPerFrame)
                tech.channelMode = (tech.channels == 1) ? "Mono" : ((tech.channels == 2) ? "Stereo" : "\(tech.channels) Channels") // MPEG header scan refines it
                
                switch asbd.mFormatID {
                case kAudioFormatMPEGLayer3:
                    tech.formatDescription = "MPEG 1.0 layer 3"
                case kAudioFormatMPEG4AAC:
                    tech.formatDescription = "MPEG-4 AAC"
                case kAudioFormatAppleLossless:
                    tech.formatDescription = "Apple Lossless (ALAC)"
                case kAudioFormatFLAC:
                    tech.formatDescription = "FLAC Lossless"
                case kAudioFormatLinearPCM:
                    tech.formatDescription = "Linear PCM"
                default:
                    tech.formatDescription = "Audio Stream (\(asbd.mFormatID))"
                }
            }
            
            // Bitrate
            var bitRate: UInt32 = 0
            var bitRateSize = UInt32(MemoryLayout<UInt32>.size)
            if AudioFileGetProperty(fileID, kAudioFilePropertyBitRate, &bitRateSize, &bitRate) == noErr && bitRate > 0 {
                tech.bitrate = Int(bitRate / 1000)
            }
            
            // Estimated duration
            var estDur: Float64 = 0
            var estDurSize = UInt32(MemoryLayout<Float64>.size)
            if AudioFileGetProperty(fileID, kAudioFilePropertyEstimatedDuration, &estDurSize, &estDur) == noErr {
                tech.duration = TimeInterval(estDur)
            }
            
            // Data offset (audio stream header found at)
            var dataOffset: Int64 = 0
            var dataOffsetSize = UInt32(MemoryLayout<Int64>.size)
            if AudioFileGetProperty(fileID, kAudioFilePropertyDataOffset, &dataOffsetSize, &dataOffset) == noErr {
                tech.headerOffset = dataOffset
            }
        }
        
        // Fallback duration and bitrate via AVURLAsset if AudioToolbox yielded 0
        if tech.duration <= 0 || tech.bitrate <= 0 {
            let asset = AVURLAsset(url: url)
            let dur = (try? await asset.load(.duration)).map(CMTimeGetSeconds) ?? 0
            if dur.isFinite && dur > 0 {
                tech.duration = dur
                if tech.bitrate <= 0 && tech.fileSize > 0 {
                    tech.bitrate = Int(Double(tech.fileSize * 8) / (dur * 1000.0))
                }
            }
        }
        
        // Scan first MP3 audio frame header to extract detailed MPEG flags
        if ["mp3", "mp2", "mp1"].contains(url.pathExtension.lowercased()) {
            scanMPEGFrameHeader(from: url, into: &tech)
        }
    }
    
    /// Parses the 4-byte MPEG frame header at the audio stream data offset
    private func scanMPEGFrameHeader(from url: URL, into tech: inout AudioTechnicalInfo) {
        guard let file = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? file.close() }
        
        // Seek to audio stream offset
        let startOffset = max(0, tech.headerOffset)
        try? file.seek(toOffset: UInt64(startOffset))
        
        // Read up to 4096 bytes to find the sync word 0xFF 0xFB/0xFA/0xF3/0xF2
        guard let chunk = try? file.read(upToCount: 4096), chunk.count >= 4 else { return }
        
        for i in 0..<(chunk.count - 3) {
            let b0 = chunk[i]
            let b1 = chunk[i + 1]
            let b2 = chunk[i + 2]
            let b3 = chunk[i + 3]
            
            // Sync word: 11 bits set (0xFF, and high 3 bits of b1 are 0xE0)
            if b0 == 0xFF && (b1 & 0xE0) == 0xE0 {
                let mpegVersion = (b1 >> 3) & 0x03
                let layer = (b1 >> 1) & 0x03
                let hasCRC = (b1 & 0x01) == 0 // 0 means CRC protected!
                
                tech.hasCRC = hasCRC
                tech.headerOffset = startOffset + Int64(i)
                
                // MPEG Version string
                let verStr = (mpegVersion == 3) ? "1.0" : ((mpegVersion == 2) ? "2.0" : "2.5")
                let layerStr = (layer == 1) ? "layer 3" : ((layer == 2) ? "layer 2" : "layer 1")
                tech.formatDescription = "MPEG \(verStr) \(layerStr)"
                tech.isMPEG = true
                // Layer I: 384; Layer II: 1152; Layer III: 1152 (MPEG 1) or 576 (MPEG 2 / 2.5)
                tech.samplesPerFrame = layer == 3 ? 384 : (layer == 2 ? 1152 : (mpegVersion == 3 ? 1152 : 576))
                
                // Bitrate lookup table (MPEG 1.0 Layer 3)
                if mpegVersion == 3 && layer == 1 {
                    let bitrateIdx = Int((b2 >> 4) & 0x0F)
                    let bitrates = [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 0]
                    if bitrateIdx < bitrates.count && bitrates[bitrateIdx] > 0 {
                        tech.bitrate = bitrates[bitrateIdx]
                    }
                }
                
                // Channel mode
                let mode = (b3 >> 6) & 0x03
                switch mode {
                case 0: tech.channelMode = "Stereo"
                case 1: tech.channelMode = "Joint Stereo"
                case 2: tech.channelMode = "Dual Channel"
                case 3: tech.channelMode = "Mono"; tech.channels = 1
                default: break
                }
                
                tech.isCopyrighted = ((b3 >> 3) & 0x01) == 1
                tech.isOriginal = ((b3 >> 2) & 0x01) == 1
                
                let emphasis = b3 & 0x03
                switch emphasis {
                case 0: tech.emphasis = "None"
                case 1: tech.emphasis = "50/15 ms"
                case 3: tech.emphasis = "CCIT J.17"
                default: tech.emphasis = "Reserved"
                }
                
                break
            }
        }
    }

    // MARK: - Non-MP3 Metadata Fallback
    
    private func writeNonMP3Metadata(_ metadata: AudioFileMetadata, to url: URL) throws {
        // Non-MP3 files (e.g. M4A/FLAC) can be edited via AVAssetExportSession or local caches
        // For now, if the file cannot be modified in-place, throw informative error
        throw NSError(domain: "MacAmp.AudioMetadataService", code: 3, userInfo: [
            NSLocalizedDescriptionKey: "In-place tag editing for .\(url.pathExtension) is not yet supported. Only MP3 ID3 tags are currently writable."
        ])
    }
}
