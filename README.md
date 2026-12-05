# SMH VPN

Android VPN client built with Flutter and sing-box.

## Advanced network settings

The Advanced Network Settings page adds configurable DNS-over-HTTPS providers (Cloudflare, Google, Quad9, or a custom HTTPS DoH endpoint), DNS address-family preference, IPv6 tunnel toggle, MTU selection, and basic reachability diagnostics for Instagram, Telegram, and WhatsApp domains.

Settings are saved with `shared_preferences` and applied to sing-box before the next connection. Existing server sources, subscription imports, server selection, sing-box tunnel, and traffic statistics remain in place.

## Diagnostic limitations

The diagnostics check public DNS/HTTPS reachability only. They do not prove that the Instagram, Telegram, or WhatsApp applications can fully connect, and they do not bypass IP-based blocking, deep packet inspection, or other network restrictions. DNS-over-TLS, automatic proxy discovery, and a serverless traffic tunnel are not implemented by these additions. Public proxies, if added in a future change, should not be treated as trusted for sensitive traffic.
