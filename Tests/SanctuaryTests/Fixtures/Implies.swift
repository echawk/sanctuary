import Foundation

extension Effect {
    static let weather = Effect("weather", implies: [.net])
}

@Effects(.weather)
func fetchWeather() {}

@Effects(.net)
func fetchNet() {}

@Effects(.net)
func narrowToWide() { fetchWeather() }

@Effects(.weather)
func wideToNarrow() { fetchNet() }

@Effects(.io)
func umbrellaOK() {
    _ = FileManager.default
    print("x")
}

@Effects(.fs)
func umbrellaNarrow() { print("x") }
