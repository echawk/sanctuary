@Effects(.net)
func viaNet() { _ = WeatherClient.forecast("milk") }

@Pure
func viaPure() { _ = WeatherClient.forecast("milk") }

@Effects(.weather)
func viaWeather() { _ = WeatherClient.forecast("milk") }
