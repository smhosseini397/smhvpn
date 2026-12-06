# SMH VPN

Android VPN client built with Flutter and sing-box.

## Advanced network settings

The Advanced Network Settings page adds configurable DNS-over-HTTPS providers (Cloudflare, Google, Quad9, or a custom HTTPS DoH endpoint), DNS address-family preference, IPv6 tunnel toggle, MTU selection, and basic reachability diagnostics for Instagram, Telegram, and WhatsApp domains.

Settings are saved with `shared_preferences` and applied to sing-box before the next connection. Existing server sources, subscription imports, server selection, sing-box tunnel, and traffic statistics remain in place.

## Diagnostic limitations

The diagnostics check public DNS/HTTPS reachability only. They do not prove that the Instagram, Telegram, or WhatsApp applications can fully connect, and they do not bypass IP-based blocking, deep packet inspection, or other network restrictions. DNS-over-TLS, automatic proxy discovery, and a serverless traffic tunnel are not implemented by these additions. Public proxies, if added in a future change, should not be treated as trusted for sensitive traffic.


## Engine and server validation

The app is built against the `sing-box-lx` core (`sing_box.core: lx`). This
retains the existing `sing_box` Flutter API and enables lx-only features such
as Xray-compatible XHTTP link parsing (including supported `extra` fields),
VLESS post-quantum encryption, REALITY hybrid key share, and AmneziaWG 2/3
where supported by the plugin. The Xray `extra` conversion does not cover
every Xray-specific field (notably `downloadSettings`). This is not the
proprietary Xray-core bundled inside Happ Plus, and it does not guarantee
that every third-party profile will work.

Server checks probe up to 100 source-ordered profiles in batches of twelve.
Each profile is tested through the proxy using HTTP HEAD; profiles that fail
HEAD receive one HTTP GET retry. Automatic connection then tries the lowest
latency successful profiles and verifies ordinary HTTPS traffic through the
Android VPN tunnel before accepting a server as connected.
