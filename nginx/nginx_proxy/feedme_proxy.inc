# Feed Me: shared settings for the proxy locations (included explicitly; not matched by *.conf).
resolver 127.0.0.11 valid=300s ipv6=off;   # Docker's DNS inside the add-on container
resolver_timeout 5s;
proxy_http_version 1.1;
proxy_ssl_server_name on;
proxy_ssl_verify on;
proxy_ssl_trusted_certificate /etc/ssl/certs/ca-certificates.crt;
proxy_ssl_verify_depth 5;
proxy_connect_timeout 10s;
proxy_read_timeout 25s;
proxy_buffering on;
# YouTube pages answer with ~10 KB of Set-Cookie headers; the 4–8 KB default makes nginx return 502.
proxy_buffer_size 32k;
proxy_buffers 16 32k;
proxy_busy_buffers_size 64k;

# Send nothing of ours upstream: no HA cookies or tokens, no LAN addresses.
proxy_set_header Host $proxy_host;
proxy_set_header Connection "";
proxy_set_header Cookie "";
proxy_set_header Authorization "";
proxy_set_header Referer "";
proxy_set_header Origin "";
proxy_set_header X-Forwarded-For "";
proxy_set_header X-Forwarded-Host "";
proxy_set_header X-Forwarded-Proto "";
proxy_set_header User-Agent "Mozilla/5.0 (compatible; FeedMe/1.0; RSS reader)";
proxy_set_header Accept "application/rss+xml, application/atom+xml, application/feed+json, application/xml;q=0.9, text/xml;q=0.9, text/html;q=0.8, */*;q=0.5";

# The response is served from HA's own origin, where the Home dashboard keeps its HA token.
# Never let it render or run as a page there: plain text, no sniffing, sandboxed, no cookies.
proxy_hide_header Set-Cookie;
proxy_hide_header Content-Type;
proxy_hide_header Content-Security-Policy;
proxy_hide_header Content-Disposition;
proxy_hide_header Access-Control-Allow-Origin;
proxy_hide_header Strict-Transport-Security;
proxy_hide_header Link;
proxy_hide_header Refresh;
proxy_hide_header Cache-Control;
proxy_hide_header Expires;
default_type "text/plain; charset=utf-8";
add_header Content-Type "text/plain; charset=utf-8" always;
add_header X-Content-Type-Options nosniff always;
add_header Content-Security-Policy "sandbox; default-src 'none'" always;
add_header Cache-Control no-store always;
add_header X-FeedMe-Proxy 1 always;

# Follow redirects here so the browser never leaves our origin (up to nginx's 10 internal redirects).
proxy_intercept_errors on;
recursive_error_pages on;
error_page 301 302 303 307 308 = @feedme_redirect;
