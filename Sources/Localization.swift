import Foundation

func l10n(_ key: String, _ values: CVarArg...) -> String {
    let format = Bundle.main.localizedString(forKey: key, value: key, table: nil)
    return values.isEmpty ? format : String(format: format, locale: .autoupdatingCurrent, arguments: values)
}

var regionLocale: Locale { .autoupdatingCurrent }

func shortTime(_ date: Date) -> String {
    date.formatted(.dateTime.hour().minute().locale(regionLocale))
}
