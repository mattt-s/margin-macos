import Foundation

enum Currency {
  private static let pattern = try! NSRegularExpression(
    pattern: #"([$£])((?:[0-9]{1,3}(?:,[0-9]{3})+|[0-9]+)(?:\.[0-9]{1,2})?)(?![0-9]|\.[0-9])"#)

  static func expanded(_ text: String, british: Bool) -> String {
    let input = text as NSString
    let output = NSMutableString(string: text)
    let words = NumberFormatter()
    words.locale = Locale(identifier: british ? "en_GB" : "en_US")
    words.numberStyle = .spellOut
    for match in pattern.matches(in: text, range: NSRange(location: 0, length: input.length))
      .reversed()
    {
      let dollars = input.substring(with: match.range(at: 1)) == "$"
      let amount = input.substring(with: match.range(at: 2)).replacingOccurrences(of: ",", with: "")
      let parts = amount.split(separator: ".")
      guard let major = Int64(parts[0]), let spelled = words.string(from: NSNumber(value: major))
      else { continue }
      let minor = parts.count == 2 ? Int(parts[1])! * (parts[1].count == 1 ? 10 : 1) : 0
      var names: [String] = []
      if major > 0 || minor == 0 {
        names.append(spelled + " " + (dollars ? "dollar" : "pound") + (major == 1 ? "" : "s"))
      }
      if minor > 0, let sub = words.string(from: NSNumber(value: minor)) {
        names.append(
          sub + " " + (dollars ? (minor == 1 ? "cent" : "cents") : (minor == 1 ? "penny" : "pence"))
        )
      }
      output.replaceCharacters(in: match.range, with: names.joined(separator: " and "))
    }
    return output as String
  }
}
