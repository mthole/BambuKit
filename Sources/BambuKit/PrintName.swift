/// Sliced job titles can contain XML entities, sometimes escaped again by
/// Studio. Use this only for plain, displayed text. The original name and
/// filename are part of job matching, print controls and filament accounting.
public enum PrintName {
    public static func display(_ name: String) -> String {
        guard name.contains("&") else { return name }
        return name.replacing(#/&(?:amp;){0,2}(amp|apos|quot|lt|gt|#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6});/#) { match in
            switch match.1 {
            case "amp": return "&"
            case "apos": return "'"
            case "quot": return "\""
            case "lt": return "<"
            case "gt": return ">"
            default:
                let hex = match.1.hasPrefix("#x") || match.1.hasPrefix("#X")
                let digits = match.1.dropFirst(hex ? 2 : 1)
                guard let number = UInt32(digits, radix: hex ? 16 : 10), let scalar = Unicode.Scalar(number)
                else { return String(match.0) }
                switch scalar.properties.generalCategory {
                case .control, .format, .lineSeparator, .paragraphSeparator, .unassigned:
                    return String(match.0)
                default: return String(scalar)
                }
            }
        }
    }
}
