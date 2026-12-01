package cl.duoc.pedidos360.bff.web;

import cl.duoc.pedidos360.bff.client.DownstreamClient;
import cl.duoc.pedidos360.bff.security.Authz;
import cl.duoc.pedidos360.bff.security.CurrentUser;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.http.ResponseEntity;
import org.springframework.security.access.prepost.PreAuthorize;
import org.springframework.security.core.Authentication;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;

/**
 * Servicios alimentados por Kafka:
 * <ul>
 *   <li>{@code GET /api/reports/metrics}: métricas en tiempo real (ms-pedidos360-reporting), Operador o Administrador;</li>
 *   <li>{@code GET /api/audit} y {@code /api/audit/summary}: auditoría de eventos (ms-pedidos360-audit), solo
 *   Administrador.</li>
 * </ul>
 */
@RestController
public class StreamingReportsController {

    private final DownstreamClient reporting;
    private final DownstreamClient audit;

    public StreamingReportsController(@Qualifier("reportingClient") DownstreamClient reporting,
                                      @Qualifier("auditClient") DownstreamClient audit) {
        this.reporting = reporting;
        this.audit = audit;
    }

    @GetMapping("/api/reports/metrics")
    @PreAuthorize(Authz.READ_STAFF)
    public ResponseEntity<Object> metrics(Authentication auth) {
        return reporting.get(b -> b.path("/api/reports/metrics").build(), CurrentUser.from(auth));
    }

    @GetMapping("/api/audit")
    @PreAuthorize(Authz.READ_ADMIN)
    public ResponseEntity<Object> audit(@RequestParam(required = false) String entity,
                                        @RequestParam(required = false) String entityId,
                                        @RequestParam(required = false) String actor,
                                        @RequestParam(required = false) String eventType,
                                        @RequestParam(required = false) String outcome,
                                        @RequestParam(defaultValue = "50") int limit,
                                        Authentication auth) {
        return audit.get(b -> {
            b.path("/api/audit").queryParam("limit", limit);
            java.util.Map<String, String> vars = new java.util.HashMap<>();
            addParam(b, vars, "entity", entity);
            addParam(b, vars, "entityId", entityId);
            addParam(b, vars, "actor", actor);
            addParam(b, vars, "eventType", eventType);
            addParam(b, vars, "outcome", outcome);
            return b.build(vars);
        }, CurrentUser.from(auth));
    }

    @GetMapping("/api/audit/summary")
    @PreAuthorize(Authz.READ_ADMIN)
    public ResponseEntity<Object> auditSummary(Authentication auth) {
        return audit.get(b -> b.path("/api/audit/summary").build(), CurrentUser.from(auth));
    }

    /** Los valores van como variables de plantilla para que se codifiquen (un usuario puede traer '@' o '+'). */
    private static void addParam(org.springframework.web.util.UriBuilder b, java.util.Map<String, String> vars,
                                 String name, String value) {
        if (value != null && !value.isBlank()) {
            b.queryParam(name, "{" + name + "}");
            vars.put(name, value);
        }
    }
}
