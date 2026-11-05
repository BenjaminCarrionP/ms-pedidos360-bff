package cl.duoc.pedidos360.bff.web;

import cl.duoc.pedidos360.bff.client.DownstreamClient;
import cl.duoc.pedidos360.bff.security.Authz;
import cl.duoc.pedidos360.bff.security.CurrentUser;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.http.HttpMethod;
import org.springframework.http.ResponseEntity;
import org.springframework.security.access.prepost.PreAuthorize;
import org.springframework.security.core.Authentication;
import org.springframework.web.bind.annotation.*;

import java.util.Map;

/**
 * Administración de RabbitMQ expuesta al frontend y al API Gateway, <b>solo para el Administrador</b>.
 * El BFF verifica el JWT, el rol y el scope, y reenvía a ms-pedidos360-rabbit-admin, que valida los datos
 * y responde con el mismo estado (201, 204, 400, 404, 409, 503...).
 */
@RestController
@RequestMapping("/api/rabbitmq")
public class RabbitMqController {

    private static final String BASE = "/api/rabbitmq";

    private final DownstreamClient rabbitAdmin;

    public RabbitMqController(@Qualifier("rabbitAdminClient") DownstreamClient rabbitAdmin) {
        this.rabbitAdmin = rabbitAdmin;
    }

    // ------------------------------------------------------------------ Colas

    @GetMapping("/queues")
    @PreAuthorize(Authz.READ_ADMIN)
    public ResponseEntity<Object> queues(Authentication auth) {
        return rabbitAdmin.get(b -> b.path(BASE + "/queues").build(), CurrentUser.from(auth));
    }

    @GetMapping("/queues/{name}")
    @PreAuthorize(Authz.READ_ADMIN)
    public ResponseEntity<Object> queue(@PathVariable String name, Authentication auth) {
        return rabbitAdmin.get(b -> b.path(BASE + "/queues/{name}").build(name), CurrentUser.from(auth));
    }

    @PostMapping("/queues")
    @PreAuthorize(Authz.WRITE_ADMIN)
    public ResponseEntity<Object> createQueue(@RequestBody Map<String, Object> body, Authentication auth) {
        return rabbitAdmin.send(HttpMethod.POST, b -> b.path(BASE + "/queues").build(), body, CurrentUser.from(auth));
    }

    @DeleteMapping("/queues/{name}")
    @PreAuthorize(Authz.WRITE_ADMIN)
    public ResponseEntity<Object> deleteQueue(@PathVariable String name,
                                              @RequestParam(defaultValue = "false") boolean ifUnused,
                                              @RequestParam(defaultValue = "false") boolean ifEmpty,
                                              Authentication auth) {
        return rabbitAdmin.send(HttpMethod.DELETE, b -> b.path(BASE + "/queues/{name}")
                .queryParam("ifUnused", ifUnused).queryParam("ifEmpty", ifEmpty).build(name), null, CurrentUser.from(auth));
    }

    @DeleteMapping("/queues/{name}/messages")
    @PreAuthorize(Authz.WRITE_ADMIN)
    public ResponseEntity<Object> purgeQueue(@PathVariable String name, Authentication auth) {
        return rabbitAdmin.send(HttpMethod.DELETE, b -> b.path(BASE + "/queues/{name}/messages").build(name), null,
                CurrentUser.from(auth));
    }

    // ------------------------------------------------------------------ Exchanges

    @GetMapping("/exchanges")
    @PreAuthorize(Authz.READ_ADMIN)
    public ResponseEntity<Object> exchanges(Authentication auth) {
        return rabbitAdmin.get(b -> b.path(BASE + "/exchanges").build(), CurrentUser.from(auth));
    }

    @PostMapping("/exchanges")
    @PreAuthorize(Authz.WRITE_ADMIN)
    public ResponseEntity<Object> createExchange(@RequestBody Map<String, Object> body, Authentication auth) {
        return rabbitAdmin.send(HttpMethod.POST, b -> b.path(BASE + "/exchanges").build(), body, CurrentUser.from(auth));
    }

    @DeleteMapping("/exchanges/{name}")
    @PreAuthorize(Authz.WRITE_ADMIN)
    public ResponseEntity<Object> deleteExchange(@PathVariable String name, Authentication auth) {
        return rabbitAdmin.send(HttpMethod.DELETE, b -> b.path(BASE + "/exchanges/{name}").build(name), null,
                CurrentUser.from(auth));
    }

    // ------------------------------------------------------------------ Bindings

    @GetMapping("/bindings")
    @PreAuthorize(Authz.READ_ADMIN)
    public ResponseEntity<Object> bindings(@RequestParam(required = false) String exchange,
                                           @RequestParam(required = false) String queue, Authentication auth) {
        return rabbitAdmin.get(b -> {
            b.path(BASE + "/bindings");
            if (exchange != null) {
                b.queryParam("exchange", "{exchange}");
            }
            if (queue != null) {
                b.queryParam("queue", "{queue}");
            }
            return b.build(params("exchange", exchange, "queue", queue));
        }, CurrentUser.from(auth));
    }

    @PostMapping("/bindings")
    @PreAuthorize(Authz.WRITE_ADMIN)
    public ResponseEntity<Object> createBinding(@RequestBody Map<String, Object> body, Authentication auth) {
        return rabbitAdmin.send(HttpMethod.POST, b -> b.path(BASE + "/bindings").build(), body, CurrentUser.from(auth));
    }

    /** La clave puede traer * o #: se envía como variable de plantilla para que se codifique (%2A, %23). */
    @DeleteMapping("/bindings")
    @PreAuthorize(Authz.WRITE_ADMIN)
    public ResponseEntity<Object> deleteBinding(@RequestParam String exchange, @RequestParam String queue,
                                                @RequestParam(defaultValue = "") String routingKey, Authentication auth) {
        return rabbitAdmin.send(HttpMethod.DELETE, b -> b.path(BASE + "/bindings")
                        .queryParam("exchange", "{exchange}").queryParam("queue", "{queue}")
                        .queryParam("routingKey", "{routingKey}")
                        .build(params("exchange", exchange, "queue", queue, "routingKey", routingKey)),
                null, CurrentUser.from(auth));
    }

    // ------------------------------------------------------------------ Mensajes de prueba

    @PostMapping("/messages")
    @PreAuthorize(Authz.WRITE_ADMIN)
    public ResponseEntity<Object> publish(@RequestBody Map<String, Object> body, Authentication auth) {
        return rabbitAdmin.send(HttpMethod.POST, b -> b.path(BASE + "/messages").build(), body, CurrentUser.from(auth));
    }

    private static Map<String, String> params(String... keyValues) {
        Map<String, String> map = new java.util.HashMap<>();
        for (int i = 0; i < keyValues.length; i += 2) {
            if (keyValues[i + 1] != null) {
                map.put(keyValues[i], keyValues[i + 1]);
            }
        }
        return map;
    }
}
