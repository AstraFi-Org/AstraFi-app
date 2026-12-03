# AstraFi App Store deployment checklist

## Deploy Supabase functions

These two functions must be deployed before the in-app account deletion and Upstox authorization flows will work:

```sh
supabase functions deploy delete-account --project-ref vldnxejhmiovdhjxxgdz
supabase functions deploy exchange-upstox-token --project-ref vldnxejhmiovdhjxxgdz
supabase secrets set UPSTOX_CLIENT_ID=<Upstox client ID> UPSTOX_CLIENT_SECRET=<Upstox client secret> UPSTOX_REDIRECT_URI=<registered redirect URI> --project-ref vldnxejhmiovdhjxxgdz
```

The Upstox secret must be stored only as a Supabase Function secret. Rotate the credential that was previously embedded in the iOS source before release. Confirm the configured redirect URI exactly matches the Upstox app registration and the callback URL in AstraFi.

After deployment, test account deletion with a test account and confirm its Supabase Auth account, `users` row, profile, financial records, and avatar are removed. Test Upstox login, token exchange, holdings refresh, and disconnect with a test Upstox account.

## Publish the privacy policy

Use the supplied [AstraFi website](https://astrafi-seven.vercel.app/) as the App Store Connect Marketing URL. Use it as the Support URL only if it clearly provides a way to contact support.

Publish [PrivacyPolicy.html](PrivacyPolicy.html) on that site at a stable, public HTTPS URL, such as `/privacy`, and verify the page opens without signing in before adding that exact page URL to App Store Connect's Privacy Policy field. The supplied homepage could not be verified as a privacy policy page.

## App Store Connect and Apple Developer account

- Confirm the App Store Connect app record uses bundle identifier `com.akash23scse1180426.developer.in`, or update the Xcode bundle identifier to match the registered App ID.
- Enable Sign in with Apple for that App ID; the project now requests the Apple sign-in entitlement.
- Complete App Privacy disclosures to match the app and its service providers.
- Provide App Review with working login credentials or a review mode, plus instructions for any account-based features.
- Confirm the legal seller/developer identity and any financial-services documentation Apple requests for the features offered.
- Add the public privacy policy URL, support contact `astrafi2580@gmail.com`, accurate listing metadata, screenshots, age rating, pricing, and availability in App Store Connect.
