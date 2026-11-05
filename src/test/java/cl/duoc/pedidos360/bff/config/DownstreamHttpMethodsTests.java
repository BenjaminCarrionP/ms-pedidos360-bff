package cl.duoc.pedidos360.bff.config;

import cl.duoc.pedidos360.bff.client.DownstreamClient;
import cl.duoc.pedidos360.bff.client.DownstreamUnavailableException;
import com.sun.net.httpserver.HttpServer;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.EnumSource;
import org.junit.jupiter.api.Test;
import org.springframework.http.HttpMethod;
import org.springframework.http.ResponseEntity;
import org.springframework.web.client.RestClient;

import java.net.InetSocketAddress;
import java.nio.charset.StandardCharsets;
import java.util.Map;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

/**
 * El cliente HTTP del BFF debe poder enviar todos los métodos que usan los controladores, en especial PATCH
 * (cambio de estado de pedidos y ajuste de stock). Se prueba contra un servidor HTTP real y mínimo, porque
 * con un cliente simulado el error "Invalid HTTP method: PATCH" de HttpURLConnection no aparece.
 */
class DownstreamHttpMethodsTests {

    HttpServer server;
    DownstreamClient client;

    @BeforeEach
    void startServer() throws Exception {
        server = HttpServer.create(new InetSocketAddress("localhost", 0), 0);
        server.createContext("/echo", exchange -> {
            byte[] body = ("{\"method\":\"" + exchange.getRequestMethod() + "\"}").getBytes(StandardCharsets.UTF_8);
            exchange.getResponseHeaders().add("Content-Type", "application/json");
            exchange.sendResponseHeaders(200, body.length);
            exchange.getResponseBody().write(body);
            exchange.close();
        });
        server.start();
        String url = "http://localhost:" + server.getAddress().getPort();
        client = new DownstreamClient("prueba", ClientsConfig.build(RestClient.builder(), url));
    }

    @AfterEach
    void stopServer() {
        server.stop(0);
    }

    enum Method { GET, POST, PUT, PATCH, DELETE }

    @ParameterizedTest
    @EnumSource(Method.class)
    void enviaCadaMetodoHttpAlMicroservicio(Method method) {
        Object body = method == Method.GET || method == Method.DELETE ? null : Map.of("status", "ACEPTADO");

        ResponseEntity<Object> response = client.send(HttpMethod.valueOf(method.name()), b -> b.path("/echo").build(),
                body, null);

        assertThat(response.getStatusCode().value()).isEqualTo(200);
        assertThat(response.getBody()).isEqualTo(Map.of("method", method.name()));
    }

    @Test
    void microservicioCaidoSeInformaComoNoDisponible() {
        server.stop(0);

        assertThatThrownBy(() -> client.get(b -> b.path("/echo").build(), null))
                .isInstanceOf(DownstreamUnavailableException.class);
    }
}
