/// Every first-party extension, in the order their commands appear in the empty state.
enum BuiltinExtensions {
    static func all(services: ServiceContainer) -> [any ANYExtension] {
        [
            ApplicationsExtension(),
            ClipboardExtension(storage: services.storage(for: "clipboard")),
            SystemExtension(),
            MacInformationExtension(),
            ColorPickerExtension(),
            ScreenMeasureExtension(),
            ColorConversionExtension(),
            FanControlExtension(),
            CalculatorExtension(storage: services.storage(for: "calculator")),
            WorldClockExtension(),
            CityExtension(),
            CurrencyExtension(storage: services.storage(for: "currency")),
            WeatherExtension(storage: services.storage(for: "weather")),
            FlightExtension(),
            TranslateExtension(storage: services.storage(for: "translate")),
            WebSearchExtension(storage: services.storage(for: "web-search")),
            EmojiExtension(storage: services.storage(for: "emoji")),
            CoreExtension(),
        ]
    }
}
