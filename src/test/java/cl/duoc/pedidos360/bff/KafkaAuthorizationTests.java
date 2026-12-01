package cl.duoc.pedidos360.bff;

import cl.duoc.pedidos360.bff.client.DownstreamClient;
import cl.duoc.pedidos360.bff.security.CognitoAuthoritiesConverter;
import org.junit.jupiter.api.Test;
import org.mockito.ArgumentCaptor;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.boot.webmvc.test.autoconfigure.AutoConfigureMockMvc;
import org.springframework.http.HttpMethod;
import org.springframework.http.HttpStatus;
import org.springframework.http.MediaType;
import org.springframework.http.ResponseEntity;
import org.springframework.security.oauth2.jwt.JwtDecoder;
import org.springframework.security.test.web.servlet.request.SecurityMockMvcRequestPostProcessors.JwtRequestPostProcessor;
import org.springframework.test.context.bean.override.mockito.MockitoBean;
import org.springframework.test.web.servlet.MockMvc;
import org.springframework.web.util.DefaultUriBuilderFactory;
import org.springframework.web.util.UriBuilder;

import java.net.URI;
import java.util.List;
import java.util.Map;
import java.util.function.Function;

import static org.assertj.core.api.Assertions.assertThat;
import static org.hamcrest.Matchers.is;
import static org.mockito.ArgumentMatchers.*;
import static org.mockito.Mockito.*;
import static org.springframework.security.test.web.servlet.request.SecurityMockMvcRequestPostProcessors.jwt;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.*;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.*;

/**
 * Rutas de Kafka: administración (solo Administrador), reportería en tiempo real (Operador y Administrador) y
 * auditoría (solo Administrador).
 */
@SpringBootTest(properties = {
        "COGNITO_USER_POOL_ID=us-east-1_TestPool1",
        "COGNITO_CLIENT_ID=4abcdefghijklmnopqrstuvwxy"})
@AutoConfigureMockMvc
class KafkaAuthorizationTests {

    static final String READ = "pedidos360/pedidos.read";
    static final String ALL_SCOPES = "openid pedidos360/pedidos.read pedidos360/pedidos.write";

    @Autowired
    MockMvc mvc;

    @MockitoBean
    JwtDecoder jwtDecoder;

    @MockitoBean(name = "kafkaAdminClient")
    DownstreamClient kafkaAdmin;

    @MockitoBean(name = "reportingClient")
    DownstreamClient reporting;

    @MockitoBean(name = "auditClient")
    DownstreamClient audit;

    static JwtRequestPostProcessor user(String scopes, String... roles) {
        return jwt().jwt(j -> j.subject("u1").claim("username", "u1").claim("token_use", "access")
                        .claim("scope", scopes).claim("cognito:groups", List.of(roles)))
                .authorities(new CognitoAuthoritiesConverter());
    }

    @Test
    void sinTokenResponde401() throws Exception {
        mvc.perform(get("/api/kafka/topics")).andExpect(status().isUnauthorized());
        mvc.perform(get("/api/reports/metrics")).andExpect(status().isUnauthorized());
        mvc.perform(get("/api/audit")).andExpect(status().isUnauthorized());
        verifyNoInteractions(kafkaAdmin, reporting, audit);
    }

    @Test
    void soloElAdministradorAdministraKafka() throws Exception {
        mvc.perform(get("/api/kafka/topics").with(user(ALL_SCOPES, "OPERADOR"))).andExpect(status().isForbidden());
        mvc.perform(post("/api/kafka/topics").with(user(ALL_SCOPES, "CLIENTE"))
                .contentType(MediaType.APPLICATION_JSON).content("{\"name\":\"x\"}")).andExpect(status().isForbidden());
        verifyNoInteractions(kafkaAdmin);

        when(kafkaAdmin.send(eq(HttpMethod.POST), any(), any(), any()))
                .thenReturn(ResponseEntity.status(HttpStatus.CREATED).body(Map.of("name", "demo.eventos")));
        mvc.perform(post("/api/kafka/topics").with(user(ALL_SCOPES, "ADMINISTRADOR"))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content("{\"name\":\"demo.eventos\",\"partitions\":3,\"replicationFactor\":3}"))
                .andExpect(status().isCreated())
                .andExpect(jsonPath("$.name", is("demo.eventos")));
    }

    @Test
    void administradorSinScopeDeEscrituraSoloLee() throws Exception {
        when(kafkaAdmin.get(any(), any())).thenReturn(ResponseEntity.ok(List.of()));

        mvc.perform(get("/api/kafka/consumer-groups").with(user(READ, "ADMINISTRADOR"))).andExpect(status().isOk());
        mvc.perform(delete("/api/kafka/topics/demo").with(user(READ, "ADMINISTRADOR"))).andExpect(status().isForbidden());
        mvc.perform(post("/api/kafka/consumer-groups/g/reset-offsets").with(user(READ, "ADMINISTRADOR"))
                .contentType(MediaType.APPLICATION_JSON).content("{}")).andExpect(status().isForbidden());
        verify(kafkaAdmin, never()).send(any(), any(), any(), any());
    }

    @Test
    void elErrorDelAdministradorSeReenviaTalCual() throws Exception {
        when(kafkaAdmin.send(eq(HttpMethod.DELETE), any(), isNull(), any()))
                .thenReturn(ResponseEntity.status(HttpStatus.CONFLICT).body(Map.of("message", "es del sistema")));

        mvc.perform(delete("/api/kafka/topics/pedidos360.pedidos.eventos").with(user(ALL_SCOPES, "ADMINISTRADOR")))
                .andExpect(status().isConflict())
                .andExpect(jsonPath("$.message", is("es del sistema")));
    }

    @Test
    void laReporteriaEsParaOperadorYAdministrador() throws Exception {
        when(reporting.get(any(), any())).thenReturn(ResponseEntity.ok(Map.of("orders", Map.of("total", 3))));

        mvc.perform(get("/api/reports/metrics").with(user(READ, "CLIENTE"))).andExpect(status().isForbidden());
        mvc.perform(get("/api/reports/metrics").with(user(READ, "OPERADOR"))).andExpect(status().isOk())
                .andExpect(jsonPath("$.orders.total", is(3)));
        mvc.perform(get("/api/reports/metrics").with(user(READ, "ADMINISTRADOR"))).andExpect(status().isOk());
    }

    @Test
    void laAuditoriaEsSoloDelAdministradorYCodificaLosFiltros() throws Exception {
        when(audit.get(any(), any())).thenReturn(ResponseEntity.ok(List.of()));

        mvc.perform(get("/api/audit").with(user(READ, "OPERADOR"))).andExpect(status().isForbidden());
        mvc.perform(get("/api/audit").with(user(READ, "ADMINISTRADOR"))
                        .param("entity", "PEDIDO").param("actor", "ana+test@pedidos360.cl"))
                .andExpect(status().isOk());

        @SuppressWarnings("unchecked")
        ArgumentCaptor<Function<UriBuilder, URI>> uri = ArgumentCaptor.forClass(Function.class);
        verify(audit).get(uri.capture(), any());
        URI target = uri.getValue().apply(new DefaultUriBuilderFactory("http://audit:8087").builder());
        assertThat(target.toString()).startsWith("http://audit:8087/api/audit?limit=50")
                .contains("entity=PEDIDO").contains("actor=ana%2Btest%40pedidos360.cl");
    }
}
