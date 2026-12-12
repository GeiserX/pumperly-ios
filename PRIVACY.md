# Pumperly privacy policy for iPhone and Apple Watch

With your permission, Pumperly uses your location to find fuel and EV charging stations and plan routes. You can change location access in Settings. We have no accounts or ads. We never sell your data, share it with data brokers or track you across apps or websites.

## Nearby stations and prices

Each feature below sends your position and a fuel code to Pumperly’s station service. EV charging has its own code. The app rounds latitude and longitude to three decimal places (about 110 m) before sending them. Each request includes the app version. It carries no user or device ID. The service may log the fuel code and the position rounded to two decimal places (about 1 km). These logs hold no user or device ID.

- **iPhone app.** When the map gets a position, the app can also fetch nearby stations for offline use. This works even without a widget. For the same fuel, the app can fetch again after 15 minutes or after you move 1 km. It waits at least a minute between these requests. If you change fuel, the app can fetch again as soon as the map gets another position.
- **iPhone widgets.** The “Cheapest nearby” widgets on the Home Screen and Lock Screen look up prices when they refresh.
- **Siri, Shortcuts and Spotlight.** A nearby search uses the fuel you ask for or your saved choice. It can run without opening the map.
- **CarPlay.** Where available, CarPlay uses your iPhone to look up stations for the car display.
- **Apple Watch.** The watch app and watch face complications make their own requests using the watch’s position.

## What each device saves

Your iPhone and watch each save the last rounded position and the time it was measured. Each app shares these with its widgets on that device.

With permission, a nearby search can send the saved position if a fresh one is unavailable. If the position is over two hours old, results refer to your “Last known area”. Searches stop using it after seven days.

The iPhone app and its widgets share one offline cache. It holds the latest station list, prices, fuel, rounded search position and time. They use it for up to 24 hours. The cache file never leaves your iPhone. A new list replaces the old one. An expired list or position stays on the device until it is replaced or location access ends. On the watch, a saved position also stays after access ends, but it is not used or sent.

When the iPhone app detects that location permission has ended, it clears both the saved position and the cache. This also happens when “Allow Once” expires or you switch to “Ask Next Time”. Without permission, the watch skips the lookup even if it has a saved position.

If you open a saved station in Apple Maps or ask CarPlay for directions, Pumperly passes the station’s name and coordinates to Maps.

## How we share your fuel choice

Your devices save your fuel choice. You can change it on the map, in settings, through Siri or Shortcuts, in CarPlay or on your watch.

Your iPhone and watch use WatchConnectivity to send each other the fuel code and the time you chose it. The latest choice wins. The phone adds a fresh random value to distinguish repeat deliveries. This sync never sends your location or station list.

The iPhone app can send your choice to the map in the URL’s `fuel` query parameter. For example, `?fuel=E5` opens the map on E5. When you pick a fuel on the map, the page tells the app.

The site saves either choice in the `pumperly-fuel` cookie. It reads the cookie on later visits to open the map on that fuel. The `pumperly-locale` cookie remembers your language. The site sets both cookies for one year. Your browser may clear them sooner.

A widget’s station link sends the station ID, the station’s coordinates and the fuel to the site. Opening a station or route link leaves your saved fuel unchanged.

## The map and website

When you use the map, only the main [pumperly.com](https://pumperly.com) page can receive your position from the app over HTTPS. It receives the coordinates at the precision you allow, along with the time and accuracy. It can also receive altitude, heading and speed when available. Embedded pages cannot request your position.

- The map requests stations for the visible area and fuel. Its own nearby list sends your fuel and coordinates rounded to two decimal places (about 1 km).
- Route planning sends the exact start, destination and any stops to Pumperly. We don’t log route queries or link them to you.
- Map providers receive requests for map tiles. For address suggestions, Pumperly forwards your search text and, when available, the map centre to a place search service.

The site counts visits and page views, including visits in the app. The counter uses no cookies. It processes your IP address without storing the raw address. Page records exclude URL query parameters and fragments. See the [website privacy policy](https://pumperly.com/en/privacy) for details.

## Contact

support@pumperly.com

Last updated in December 2026.
