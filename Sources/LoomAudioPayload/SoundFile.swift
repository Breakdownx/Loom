import Foundation

extension LoomAudioPayload {
    public static func decodeFile(_ data: Data, limits: LoomAudioLimits) throws -> LoomAudioPayload {
        guard data.count <= limits.maxFileBytes else { throw LoomAudioPayloadError.limitExceeded }
        let bytes = [UInt8](data)
        guard let container = LoomAudioContainer.sniff(data) else {
            if FLACFile.starts(bytes) { return try FLACFile(bytes).decode(limits: limits) }
            if InterchangeFile.starts(bytes) { return try InterchangeFile(bytes).decode(limits: limits) }
            if OggFile.starts(bytes) {
                let file = try OggFile(bytes, streamStartingWith: VorbisHeader.magic)
                return try SoundTrack(vorbis: file, limits: limits).decode(file.bytes, limits: limits)
            }
            if MP3File.starts(bytes) { return try SoundTrack(mp3: bytes).decode(bytes, limits: limits) }
            throw LoomAudioPayloadError.badMagic
        }
        switch container {
        case .wav: return try decodeWave(data, limits: limits)
        case .aac: return try SoundTrack(adts: bytes).decode(bytes, limits: limits)
        case .m4a: return try SoundTrack(movie: bytes).decode(bytes, limits: limits)
        case .caf: return try CoreAudioFile(bytes).decode(bytes, limits: limits)
        }
    }
}

struct SoundTrack {
    enum Codec {
        case aac(AACConfiguration)
        case alac(ALACDecoder)
        case mp3(MP3Header, channels: Int)
        case vorbis(VorbisDecoder)

        var rate: Int {
            switch self {
            case .aac(let configuration): configuration.rate
            case .alac(let decoder): decoder.rate
            case .mp3(let header, _): header.rate
            case .vorbis(let decoder): decoder.header.rate
            }
        }

        var channels: Int {
            switch self {
            case .aac(let configuration): configuration.channels
            case .alac(let decoder): decoder.channels
            case .mp3(_, let channels): channels
            case .vorbis(let decoder): decoder.header.channels
            }
        }
    }

    static let shortestPacket = 4

    let codec: Codec
    var packets: [Range<Int>]
    var skipped = 0
    var end = Int.max

    func decode(_ bytes: [UInt8], limits: LoomAudioLimits) throws -> LoomAudioPayload {
        let rate = codec.rate, channels = codec.channels
        guard channels <= limits.maxChannels, rate >= limits.minSampleRate, rate <= limits.maxSampleRate, skipped >= 0, skipped < end,
              packets.reduce(0, { $0 + $1.count }) <= bytes.count else {
            throw LoomAudioPayloadError.badFormat
        }
        let longest = min(limits.maxFrames(sampleRate: rate), max(0, limits.maxPayloadBytes - LoomAudioPayload.headerSize) / 4 / channels)
        guard skipped <= longest else { throw LoomAudioPayloadError.limitExceeded }
        var planes = [[Float]](repeating: [], count: channels), unheard = skipped
        func reserve(_ frameLength: Int) {
            let room = min(packets.count * frameLength, min(longest, end - skipped) + frameLength)
            for index in planes.indices { planes[index].reserveCapacity(index == 0 ? room * channels : room) }
        }
        func collect(_ packet: (inout [[Float]]) throws -> Void) throws -> Bool {
            try packet(&planes)
            let silent = min(unheard, planes[0].count)
            if silent > 0 { for index in planes.indices { planes[index].removeFirst(silent) } }
            unheard -= silent
            let isComplete = planes[0].count >= end - skipped
            guard min(planes[0].count, end - skipped) <= longest else { throw LoomAudioPayloadError.limitExceeded }
            return isComplete
        }
        switch codec {
        case .aac(let configuration):
            reserve(AACDecoder.frameLength)
            var decoder = AACDecoder(configuration)
            for packet in packets {
                var bits = SoundBits(bytes, packet)
                if try collect({ try decoder.decode(&bits, into: &$0) }) { break }
            }
        case .alac(var decoder):
            reserve(decoder.frameLength)
            for packet in packets where try collect({ try decoder.decode(bytes, packet, into: &$0) }) { break }
        case .mp3(let header, let channels):
            var decoder = MP3Decoder(header, channels: channels)
            for packet in packets where try collect({ decoder.decode(bytes, packet, into: &$0) }) { break }
        case .vorbis(var decoder):
            guard end - skipped <= longest else { throw LoomAudioPayloadError.limitExceeded }
            let room = min(longest, end - skipped) + decoder.header.sizes[1] / 2
            for index in planes.indices { planes[index].reserveCapacity(index == 0 ? room * channels : room) }
            for packet in packets where try collect({ try decoder.decode(bytes, packet, into: &$0) }) { break }
        }
        let frames = min(planes[0].count, end - skipped)
        guard frames > 0 else { throw LoomAudioPayloadError.badFormat }
        var samples = planes[0]
        planes[0] = []
        samples.removeLast(samples.count - frames)
        for plane in planes.dropFirst() { samples += plane[..<frames] }
        var peakBits: UInt32 = 0
        for index in 0..<samples.count {
            let sample = samples[index]
            peakBits = max(peakBits, sample.bitPattern & 0x7fff_ffff)
            samples[index] = min(max(sample, -LoomAudioPayload.maxAmplitude), LoomAudioPayload.maxAmplitude)
        }
        guard peakBits < Float.infinity.bitPattern else { throw LoomAudioPayloadError.badSamples }
        return LoomAudioPayload(sampleRate: rate, channels: channels, frames: frames, samples: samples)
    }
}

extension SoundTrack {
    init(mp3 bytes: [UInt8]) throws {
        let file = try MP3File(bytes)
        self.init(codec: .mp3(file.header, channels: file.channels), packets: file.packets, skipped: file.skipped, end: file.end)
    }

    init(adts bytes: [UInt8]) throws {
        var packets: [Range<Int>] = [], configuration: AACConfiguration?, offset = 0
        while offset < bytes.count {
            if bytes.count - offset == 128, bytes[offset...].starts(with: "TAG".utf8) { break }
            var bits = SoundBits(bytes, offset..<bytes.count)
            guard bits.left >= 56 else { throw LoomAudioPayloadError.truncated }
            guard bits.read(12) == 0xfff else { throw LoomAudioPayloadError.badFormat }
            bits.skip(3)
            let header = bits.flag() ? 7 : 9
            guard bits.read(2) == 1 else { throw LoomAudioPayloadError.badFormat }
            let rate = bits.read(4)
            bits.skip(1)
            let found = try AACConfiguration(rateIndex: rate, channels: bits.read(3))
            bits.skip(4)
            let length = bits.read(13)
            bits.skip(11)
            guard configuration ?? found == found, bits.read(2) == 0, length > header else { throw LoomAudioPayloadError.badFormat }
            guard length <= bytes.count - offset else { throw LoomAudioPayloadError.truncated }
            packets.append((offset + header)..<(offset + length))
            configuration = found
            offset += length
        }
        guard let configuration else { throw LoomAudioPayloadError.badFormat }
        self.init(codec: .aac(configuration), packets: packets)
    }

    static func aac(descriptor bytes: [UInt8], _ range: Range<Int>) throws -> Codec {
        var bits = SoundBits(bytes, range)
        func enter(_ tag: Int) throws -> Int {
            guard bits.read(8) == tag else { throw LoomAudioPayloadError.badFormat }
            var length = 0
            for _ in 0..<4 {
                let byte = bits.read(8)
                length = length << 7 | byte & 127
                if byte < 128 { break }
            }
            guard length * 8 <= bits.left else { throw LoomAudioPayloadError.truncated }
            return length
        }
        _ = try enter(3)
        bits.skip(16)
        let hasDependency = bits.flag(), hasAddress = bits.flag(), hasClock = bits.flag()
        bits.skip(5)
        if hasDependency { bits.skip(16) }
        if hasAddress { bits.skip(bits.read(8) * 8) }
        if hasClock { bits.skip(16) }
        _ = try enter(4)
        guard [0x40, 0x67].contains(bits.read(8)) else { throw LoomAudioPayloadError.badFormat }
        bits.skip(96)
        let length = try enter(5), start = range.upperBound - bits.left / 8
        var setup = SoundBits(bytes, start..<(start + length))
        return .aac(try AACConfiguration(&setup))
    }
}
