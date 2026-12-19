# Q1 — Moving 40 Ingress objects to Gateway API without downtime

I would group the Ingresses by hostname and owner. Several objects can contribute paths to one host, so I would move those paths together. I would inventory certificates, redirects, rewrites, authentication and timeouts, then record baseline error rates and p95 latency per host.

I would select a conformant controller that supports those features. Alongside ingress-nginx, I would install the Gateway API CRDs and controller, configure a GatewayClass and expose a Gateway on a separate address. I would restrict which namespaces can attach HTTPRoutes and keep both configurations in sync.

I would check that the Gateway is `Programmed` and each route reports `Accepted` and `ResolvedRefs` for its intended parent. Using `curl --resolve`, I would compare both addresses with the original hostname and TLS SNI. Regex case sensitivity, path precedence and authentication annotations are likely trouble spots. I would test denied requests as well as successful ones.

Starting with a low-risk hostname, I would shift traffic gradually at the upstream load balancer. I would compare TLS errors, redirects, authentication failures, 5xx rates and latency. Any regression would send traffic back to ingress-nginx. After the last batch passes peak traffic, I would drain connections and retain the old controller through the rollback window before removing it.
