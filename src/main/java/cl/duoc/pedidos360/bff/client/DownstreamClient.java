package cl.duoc.pedidos360.bff.client;

import cl.duoc.pedidos360.bff.security.CurrentUser;
import org.springframework.http.HttpMethod;
import org.springframework.http.HttpStatus;
import org.springframework.http.MediaType;
import org.springframework.http.ResponseEntity;
import org.springframework.web.client.ResourceAccessException;
import org.springframework.web.client.RestClient;
import org.springframework.web.util.UriBuilder;

import java.net.URI;
import java.util.Map;
import java.util.function.Function;

/**
 * Llamada HTTP a un microservicio interno. La respuesta (estado + JSON) se devuelve tal cual
 * al frontend, de modo que los 400/404/409 de las reglas de negocio llegan intactos.
 * El BFF agrega headers con la identidad ya validada para trazabilidad.
 */
public class DownstreamClient {

    private final String serviceName;
    private final RestClient rest;

    public DownstreamClient(String serviceName, RestClient rest) {
        this.serviceName = serviceName;
        this.rest = rest;
    }

    public ResponseEntity<Object> get(Function<UriBuilder, URI> uri, CurrentUser user) {
        return send(HttpMethod.GET, uri, null, user);
    }

    public ResponseEntity<Object> send(HttpMethod method, Function<UriBuilder, URI> uri, Object body, CurrentUser user) {
        try {
            RestClient.RequestBodySpec spec = rest.method(method).uri(uri).headers(h -> {
                h.setAccept(java.util.List.of(MediaType.APPLICATION_JSON));
                if (user != null) {
                    h.set("X-User-Id", user.id());
                    h.set("X-User-Name", user.username());
                    h.set("X-User-Roles", String.join(",", user.roles()));
                }
            });
            if (body != null) {
                spec.contentType(MediaType.APPLICATION_JSON).body(body);
            }
            return spec.exchange((request, response) -> {
                if (response.getStatusCode().isSameCodeAs(HttpStatus.NO_CONTENT)) {
                    return ResponseEntity.noContent().build();
                }
                Object payload = response.bodyTo(Object.class);
                return ResponseEntity.status(response.getStatusCode()).body(payload);
            });
        } catch (ResourceAccessException ex) {
            throw new DownstreamUnavailableException(serviceName);
        }
    }

    /** Obtiene un recurso como mapa (para revisar, por ejemplo, el dueño de un pedido). */
    @SuppressWarnings("unchecked")
    public ResponseEntity<Map<String, Object>> getAsMap(Function<UriBuilder, URI> uri, CurrentUser user) {
        ResponseEntity<Object> response = get(uri, user);
        Object body = response.getBody();
        Map<String, Object> map = body instanceof Map<?, ?> m ? (Map<String, Object>) m : Map.of();
        return ResponseEntity.status(response.getStatusCode()).body(map);
    }
}
