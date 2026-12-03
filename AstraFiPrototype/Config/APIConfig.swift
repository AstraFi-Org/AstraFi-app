import Foundation

struct APIConfig {
    // OAuth client credentials belong on a trusted backend, never in an iOS binary.
    static let upstoxAPIKey = "8c3ba9da-fc21-47f9-8697-a4d1a6174157"
    static let redirectURI = "https://astrafi-upstox-callback.netlify.app/upstox-callback/"
}
