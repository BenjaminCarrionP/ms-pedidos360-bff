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
 * Administración de Kafka expuesta al API Gateway, <b>solo para el Administrador</b>. El BFF verifica el JWT,
 * el rol y el scope, y reenvía a ms-pedidos360-kafka-admin, que valida los datos y responde con el mismo estado
 * (201, 204, 400, 404, 409, 503...).
 */
@RestController
@RequestMapping("/api/kafka")
public class KafkaController {

    private static final String BASE = "/api/kafka";

    private final DownstreamClient kafkaAdmin;

    public KafkaController(@Qualifier("kafkaAdminClient") DownstreamClient kafkaAdmin) {
        this.kafkaAdmin = kafkaAdmin;
    }

    // ------------------------------------------------------------------ Clúster y tópicos

    @GetMapping("/cluster")
    @PreAuthorize(Authz.READ_ADMIN)
    public ResponseEntity<Object> cluster(Authentication auth) {
        return kafkaAdmin.get(b -> b.path(BASE + "/cluster").build(), CurrentUser.from(auth));
    }

    @GetMapping("/topics")
    @PreAuthorize(Authz.READ_ADMIN)
    public ResponseEntity<Object> topics(@RequestParam(defaultValue = "false") boolean internal, Authentication auth) {
        return kafkaAdmin.get(b -> b.path(BASE + "/topics").queryParam("internal", internal).build(),
                CurrentUser.from(auth));
    }

    @GetMapping("/topics/{name}")
    @PreAuthorize(Authz.READ_ADMIN)
    public ResponseEntity<Object> topic(@PathVariable String name, @RequestParam(defaultValue = "false") boolean defaults,
                                        Authentication auth) {
        return kafkaAdmin.get(b -> b.path(BASE + "/topics/{name}").queryParam("defaults", defaults).build(name),
                CurrentUser.from(auth));
    }

    @PostMapping("/topics")
    @PreAuthorize(Authz.WRITE_ADMIN)
    public ResponseEntity<Object> createTopic(@RequestBody Map<String, Object> body, Authentication auth) {
        return kafkaAdmin.send(HttpMethod.POST, b -> b.path(BASE + "/topics").build(), body, CurrentUser.from(auth));
    }

    @PatchMapping("/topics/{name}/configs")
    @PreAuthorize(Authz.WRITE_ADMIN)
    public ResponseEntity<Object> updateConfigs(@PathVariable String name, @RequestBody Map<String, Object> body,
                                                Authentication auth) {
        return kafkaAdmin.send(HttpMethod.PATCH, b -> b.path(BASE + "/topics/{name}/configs").build(name), body,
                CurrentUser.from(auth));
    }

    @PostMapping("/topics/{name}/partitions")
    @PreAuthorize(Authz.WRITE_ADMIN)
    public ResponseEntity<Object> increasePartitions(@PathVariable String name, @RequestBody Map<String, Object> body,
                                                     Authentication auth) {
        return kafkaAdmin.send(HttpMethod.POST, b -> b.path(BASE + "/topics/{name}/partitions").build(name), body,
                CurrentUser.from(auth));
    }

    @DeleteMapping("/topics/{name}")
    @PreAuthorize(Authz.WRITE_ADMIN)
    public ResponseEntity<Object> deleteTopic(@PathVariable String name, Authentication auth) {
        return kafkaAdmin.send(HttpMethod.DELETE, b -> b.path(BASE + "/topics/{name}").build(name), null,
                CurrentUser.from(auth));
    }

    // ------------------------------------------------------------------ Mensajes

    @GetMapping("/topics/{name}/messages")
    @PreAuthorize(Authz.READ_ADMIN)
    public ResponseEntity<Object> peek(@PathVariable String name, @RequestParam(required = false) Integer partition,
                                       @RequestParam(defaultValue = "10") int limit, Authentication auth) {
        return kafkaAdmin.get(b -> {
            b.path(BASE + "/topics/{name}/messages").queryParam("limit", limit);
            if (partition != null) {
                b.queryParam("partition", partition);
            }
            return b.build(name);
        }, CurrentUser.from(auth));
    }

    @PostMapping("/topics/{name}/messages")
    @PreAuthorize(Authz.WRITE_ADMIN)
    public ResponseEntity<Object> publish(@PathVariable String name, @RequestBody Map<String, Object> body,
                                          Authentication auth) {
        return kafkaAdmin.send(HttpMethod.POST, b -> b.path(BASE + "/topics/{name}/messages").build(name), body,
                CurrentUser.from(auth));
    }

    // ------------------------------------------------------------------ Consumer groups

    @GetMapping("/consumer-groups")
    @PreAuthorize(Authz.READ_ADMIN)
    public ResponseEntity<Object> groups(Authentication auth) {
        return kafkaAdmin.get(b -> b.path(BASE + "/consumer-groups").build(), CurrentUser.from(auth));
    }

    @GetMapping("/consumer-groups/{groupId}")
    @PreAuthorize(Authz.READ_ADMIN)
    public ResponseEntity<Object> group(@PathVariable String groupId, Authentication auth) {
        return kafkaAdmin.get(b -> b.path(BASE + "/consumer-groups/{groupId}").build(groupId), CurrentUser.from(auth));
    }

    @PostMapping("/consumer-groups/{groupId}/reset-offsets")
    @PreAuthorize(Authz.WRITE_ADMIN)
    public ResponseEntity<Object> resetOffsets(@PathVariable String groupId, @RequestBody Map<String, Object> body,
                                               Authentication auth) {
        return kafkaAdmin.send(HttpMethod.POST,
                b -> b.path(BASE + "/consumer-groups/{groupId}/reset-offsets").build(groupId), body,
                CurrentUser.from(auth));
    }

    @DeleteMapping("/consumer-groups/{groupId}")
    @PreAuthorize(Authz.WRITE_ADMIN)
    public ResponseEntity<Object> deleteGroup(@PathVariable String groupId, Authentication auth) {
        return kafkaAdmin.send(HttpMethod.DELETE, b -> b.path(BASE + "/consumer-groups/{groupId}").build(groupId),
                null, CurrentUser.from(auth));
    }
}
