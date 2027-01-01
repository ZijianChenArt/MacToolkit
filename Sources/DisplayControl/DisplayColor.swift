/// Only the four discrete values advertised by 32X3A under VCP 14.
/// These are nominal MCCS presets, not measurements of the white point.
enum DisplayTemperature: UInt8, CaseIterable {
    case warm = 0x05, normal = 0x06, cool = 0x08, user = 0x0B
    var name: String {
        switch self {
        case .warm: return "暖色"
        case .normal: return "正常"
        case .cool: return "冷色"
        case .user: return "自定义"
        }
    }
    var detail: String {
        switch self {
        case .warm: return "6500 K"
        case .normal: return "7500 K"
        case .cool: return "9300 K"
        case .user: return "RGB 增益"
        }
    }
}
