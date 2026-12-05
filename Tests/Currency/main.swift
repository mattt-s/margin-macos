import Foundation

for british in [false, true] {
  for (input, expected) in [
    ("$12.50", "twelve dollars and fifty cents"), ("$1.01", "one dollar and one cent"),
    ("£0.01", "one penny"), ("$0.50", "fifty cents"), ("£2.30", "two pounds and thirty pence"),
    ("$1,000", "one thousand dollars"), ("$1.234", "$1.234"),
  ] {
    precondition(Currency.expanded(input, british: british) == expected, input)
  }
}
print("US and UK currency normalization passed")
