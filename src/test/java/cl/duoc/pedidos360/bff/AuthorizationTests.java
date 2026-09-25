package cl.duoc.pedidos360.bff;

import cl.duoc.pedidos360.bff.client.DownstreamClient;
import cl.duoc.pedidos360.bff.security.CognitoAuthoritiesConverter;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.boot.webmvc.test.autoconfigure.AutoConfigureMockMvc;
import org.springframework.http.HttpMethod;
import org.springframework.http.HttpStatus;
import org.springframework.http.MediaType;
import org.springframework.http.ResponseEntity;
import org.springframework.security.oauth2.jwt.BadJwtException;
import org.springframework.security.oauth2.jwt.JwtDecoder;
import org.springframework.security.test.web.servlet.request.SecurityMockMvcRequestPostProcessors.JwtRequestPostProcessor;
import org.springframework.test.context.bean.override.mockito.MockitoBean;
import org.springframework.test.web.servlet.MockMvc;

import java.util.List;
import java.util.Map;

import static org.hamcrest.Matchers.*;
import static org.mockito.ArgumentMatchers.*;
import static org.mockito.Mockito.*;
import static org.springframework.security.test.web.servlet.request.SecurityMockMvcRequestPostProcessors.jwt;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.*;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.*;

/**
 * Autorización del BFF: 401 sin token o con token inválido, 403 sin rol/scope suficiente,
 * y reglas por actor (Cliente, Operador, Administrador).
 */
@SpringBootTest(properties = {
        "COGNITO_USER_POOL_ID=us-east-1_TestPool1",
        "COGNITO_CLIENT_ID=4abcdefghijklmnopqrstuvwxy"})
@AutoConfigureMockMvc
class AuthorizationTests {

    static final String READ = "pedidos360/pedidos.read";
    static final String ALL_SCOPES = "openid pedidos360/pedidos.read pedidos360/pedidos.write";

    @Autowired
    MockMvc mvc;

    @MockitoBean
    JwtDecoder jwtDecoder;

    @MockitoBean(name = "ordersClient")
    DownstreamClient orders;

    @MockitoBean(name = "catalogClient")
    DownstreamClient catalog;

    static JwtRequestPostProcessor user(String oid, String scopes, String... roles) {
        return jwt().jwt(j -> j
                        .subject(oid)
                        .claim("username", oid)
                        .claim("email", oid + "@pedidos360.cl")
                        .claim("token_use", "access")
                        .claim("scope", scopes)
                        .claim("cognito:groups", List.of(roles)))
                .authorities(new CognitoAuthoritiesConverter());
    }

    static ResponseEntity<Object> ok(Object body) {
        return ResponseEntity.ok(body);
    }

    // ---------- 401 ----------

    @Test
    void sinTokenResponde401() throws Exception {
        mvc.perform(get("/api/orders"))
                .andExpect(status().isUnauthorized())
                .andExpect(header().exists("WWW-Authenticate"))
                .andExpect(jsonPath("$.message", containsString("Falta el access token")));
    }

    @Test
    void tokenInvalidoOExpiradoResponde401() throws Exception {
        when(jwtDecoder.decode("token-vencido")).thenThrow(new BadJwtException("Jwt expired at 2026-01-01T00:00:00Z"));
        mvc.perform(get("/api/orders").header("Authorization", "Bearer token-vencido"))
                .andExpect(status().isUnauthorized())
                .andExpect(jsonPath("$.message", containsString("Token inválido")));
        verifyNoInteractions(orders);
    }

    @Test
    void healthEsPublico() throws Exception {
        mvc.perform(get("/actuator/health")).andExpect(status().isOk());
    }

    // ---------- 403 por rol o scope ----------

    @Test
    void usuarioSinRolRecibe403PeroPuedeVerSuPerfil() throws Exception {
        // El mensaje explica qué trae el token: aquí, un token válido pero sin grupos de Cognito.
        mvc.perform(get("/api/orders").with(user("u0", ALL_SCOPES)))
                .andExpect(status().isForbidden())
                .andExpect(jsonPath("$.message", containsString("roles=[]")));
        mvc.perform(get("/api/me").with(user("u0", ALL_SCOPES)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.mainRole", is("SIN_ROL")));
    }

    @Test
    void sinScopeDeEscrituraNoPuedeCrearPedidos() throws Exception {
        mvc.perform(post("/api/orders").with(user("c1", READ, "CLIENTE"))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content("{\"items\":[{\"productId\":1,\"quantity\":1}]}"))
                .andExpect(status().isForbidden());
    }

    @Test
    void clienteYOperadorNoPuedenCrearProductos() throws Exception {
        String product = "{\"sku\":\"X-1\",\"name\":\"X\",\"price\":100,\"stock\":1}";
        mvc.perform(post("/api/catalog/products").with(user("c1", ALL_SCOPES, "CLIENTE"))
                        .contentType(MediaType.APPLICATION_JSON).content(product))
                .andExpect(status().isForbidden())
                .andExpect(jsonPath("$.message", containsString("rol o scope")));
        mvc.perform(post("/api/catalog/products").with(user("o1", ALL_SCOPES, "OPERADOR"))
                        .contentType(MediaType.APPLICATION_JSON).content(product))
                .andExpect(status().isForbidden());
        verifyNoInteractions(catalog);
    }

    @Test
    void administradorCreaProductos() throws Exception {
        when(catalog.send(eq(HttpMethod.POST), any(), any(), any()))
                .thenReturn(ResponseEntity.status(HttpStatus.CREATED).body(Map.of("id", 7)));
        mvc.perform(post("/api/catalog/products").with(user("a1", ALL_SCOPES, "ADMINISTRADOR"))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content("{\"sku\":\"X-1\",\"name\":\"X\",\"price\":100,\"stock\":1}"))
                .andExpect(status().isCreated())
                .andExpect(jsonPath("$.id", is(7)));
    }

    @Test
    void operadorAjustaStockPeroClienteNo() throws Exception {
        when(catalog.send(eq(HttpMethod.PATCH), any(), any(), any())).thenReturn(ok(Map.of("stock", 12)));
        mvc.perform(patch("/api/catalog/products/1/stock").with(user("o1", ALL_SCOPES, "OPERADOR"))
                        .contentType(MediaType.APPLICATION_JSON).content("{\"delta\":2}"))
                .andExpect(status().isOk());
        mvc.perform(patch("/api/catalog/products/1/stock").with(user("c1", ALL_SCOPES, "CLIENTE"))
                        .contentType(MediaType.APPLICATION_JSON).content("{\"delta\":2}"))
                .andExpect(status().isForbidden());
    }

    @Test
    void soloAdministradorEliminaPedidos() throws Exception {
        mvc.perform(delete("/api/orders/1").with(user("o1", ALL_SCOPES, "OPERADOR")))
                .andExpect(status().isForbidden());
        when(orders.send(eq(HttpMethod.DELETE), any(), any(), any())).thenReturn(ResponseEntity.noContent().build());
        mvc.perform(delete("/api/orders/1").with(user("a1", ALL_SCOPES, "ADMINISTRADOR")))
                .andExpect(status().isNoContent());
    }

    // ---------- Reglas por actor sobre pedidos ----------

    @Test
    void clienteSoloVeSusPedidos() throws Exception {
        when(orders.get(any(), any())).thenReturn(ok(List.of()));
        mvc.perform(get("/api/orders").param("customerId", "otro-cliente").with(user("c1", ALL_SCOPES, "CLIENTE")))
                .andExpect(status().isOk());
        // Se verifica que el BFF llamó a orders filtrando por el sub del token y no por el parámetro recibido.
        verify(orders).get(argThat(uri -> uri.apply(org.springframework.web.util.UriComponentsBuilder.newInstance())
                .toString().contains("customerId=c1")), any());
    }

    @Test
    void clienteNoPuedeVerPedidoAjeno() throws Exception {
        when(orders.getAsMap(any(), any())).thenReturn(ResponseEntity.ok(Map.of("id", 5, "customerId", "c2",
                "status", "CREADO")));
        mvc.perform(get("/api/orders/5").with(user("c1", ALL_SCOPES, "CLIENTE")))
                .andExpect(status().isForbidden())
                .andExpect(jsonPath("$.message", containsString("propios pedidos")));
        mvc.perform(get("/api/orders/5").with(user("o1", ALL_SCOPES, "OPERADOR")))
                .andExpect(status().isOk());
    }

    @Test
    void clienteCreaPedidoASuNombre() throws Exception {
        when(orders.send(eq(HttpMethod.POST), any(), any(), any()))
                .thenReturn(ResponseEntity.status(HttpStatus.CREATED).body(Map.of("id", 1, "status", "CREADO")));
        mvc.perform(post("/api/orders").with(user("c1", ALL_SCOPES, "CLIENTE"))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content("{\"customerId\":\"intento-suplantar\",\"items\":[{\"productId\":1,\"quantity\":2}]}"))
                .andExpect(status().isCreated());
        verify(orders).send(eq(HttpMethod.POST), any(),
                argThat(body -> body instanceof Map<?, ?> m && "c1".equals(m.get("customerId"))), any());
    }

    @Test
    void clienteSoloPuedeCancelarSuPedidoCreado() throws Exception {
        when(orders.getAsMap(any(), any())).thenReturn(ResponseEntity.ok(Map.of("id", 5, "customerId", "c1",
                "status", "CREADO")));
        when(orders.send(eq(HttpMethod.PATCH), any(), any(), any())).thenReturn(ok(Map.of("status", "CANCELADO")));

        mvc.perform(patch("/api/orders/5/status").with(user("c1", ALL_SCOPES, "CLIENTE"))
                        .contentType(MediaType.APPLICATION_JSON).content("{\"status\":\"ACEPTADO\"}"))
                .andExpect(status().isForbidden());
        mvc.perform(patch("/api/orders/5/status").with(user("c1", ALL_SCOPES, "CLIENTE"))
                        .contentType(MediaType.APPLICATION_JSON).content("{\"status\":\"CANCELADO\"}"))
                .andExpect(status().isOk());
    }

    @Test
    void reglaDeNegocioInvalidaLlegaComo409() throws Exception {
        when(orders.send(eq(HttpMethod.PATCH), any(), any(), any())).thenReturn(ResponseEntity.status(409)
                .body(Map.of("status", 409, "message", "Transición inválida: CREADO → DESPACHADO")));
        mvc.perform(patch("/api/orders/5/status").with(user("o1", ALL_SCOPES, "OPERADOR"))
                        .contentType(MediaType.APPLICATION_JSON).content("{\"status\":\"DESPACHADO\"}"))
                .andExpect(status().isConflict())
                .andExpect(jsonPath("$.message", containsString("Transición inválida")));
    }

    @Test
    void dashboardDistintoPorRol() throws Exception {
        when(orders.get(any(), any())).thenReturn(ok(Map.of("totalOrders", 3)));
        when(catalog.get(any(), any())).thenReturn(ok(Map.of("lowStockProducts", 2)));

        mvc.perform(get("/api/dashboard").with(user("c1", ALL_SCOPES, "CLIENTE")))
                .andExpect(jsonPath("$.role", is("CLIENTE")))
                .andExpect(jsonPath("$.catalog").doesNotExist());
        mvc.perform(get("/api/dashboard").with(user("a1", ALL_SCOPES, "ADMINISTRADOR")))
                .andExpect(jsonPath("$.role", is("ADMINISTRADOR")))
                .andExpect(jsonPath("$.catalog.lowStockProducts", is(2)));
    }
}
