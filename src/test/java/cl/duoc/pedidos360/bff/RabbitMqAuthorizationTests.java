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

/** La administración de RabbitMQ solo está disponible para el Administrador y se reenvía a ms-pedidos360-rabbit-admin. */
@SpringBootTest(properties = {
        "COGNITO_USER_POOL_ID=us-east-1_TestPool1",
        "COGNITO_CLIENT_ID=4abcdefghijklmnopqrstuvwxy"})
@AutoConfigureMockMvc
class RabbitMqAuthorizationTests {

    static final String READ = "pedidos360/pedidos.read";
    static final String ALL_SCOPES = "openid pedidos360/pedidos.read pedidos360/pedidos.write";

    @Autowired
    MockMvc mvc;

    @MockitoBean
    JwtDecoder jwtDecoder;

    @MockitoBean(name = "rabbitAdminClient")
    DownstreamClient rabbitAdmin;

    static JwtRequestPostProcessor user(String scopes, String... roles) {
        return jwt().jwt(j -> j.subject("u1").claim("username", "u1").claim("token_use", "access")
                        .claim("scope", scopes).claim("cognito:groups", List.of(roles)))
                .authorities(new CognitoAuthoritiesConverter());
    }

    @Test
    void sinTokenResponde401() throws Exception {
        mvc.perform(get("/api/rabbitmq/queues")).andExpect(status().isUnauthorized());
        verifyNoInteractions(rabbitAdmin);
    }

    @Test
    void operadorYClienteNoAdministranRabbitMq() throws Exception {
        mvc.perform(get("/api/rabbitmq/queues").with(user(ALL_SCOPES, "OPERADOR"))).andExpect(status().isForbidden());
        mvc.perform(post("/api/rabbitmq/queues").with(user(ALL_SCOPES, "CLIENTE"))
                        .contentType(MediaType.APPLICATION_JSON).content("{\"name\":\"x\"}"))
                .andExpect(status().isForbidden());
        verifyNoInteractions(rabbitAdmin);
    }

    @Test
    void administradorSinScopeDeEscrituraSoloPuedeLeer() throws Exception {
        when(rabbitAdmin.get(any(), any())).thenReturn(ResponseEntity.ok(List.of()));

        mvc.perform(get("/api/rabbitmq/queues").with(user(READ, "ADMINISTRADOR"))).andExpect(status().isOk());
        mvc.perform(delete("/api/rabbitmq/queues/demo").with(user(READ, "ADMINISTRADOR")))
                .andExpect(status().isForbidden());
        verify(rabbitAdmin, never()).send(any(), any(), any(), any());
    }

    @Test
    void administradorCreaUnaColaYSeReenviaLaRespuestaTalCual() throws Exception {
        when(rabbitAdmin.send(eq(HttpMethod.POST), any(), any(), any()))
                .thenReturn(ResponseEntity.status(HttpStatus.CREATED).body(Map.of("name", "demo.cola")));

        mvc.perform(post("/api/rabbitmq/queues").with(user(ALL_SCOPES, "ADMINISTRADOR"))
                        .contentType(MediaType.APPLICATION_JSON).content("{\"name\":\"demo.cola\"}"))
                .andExpect(status().isCreated())
                .andExpect(jsonPath("$.name", is("demo.cola")));
    }

    @Test
    void eliminarBindingCodificaLosComodinesDeLaClave() throws Exception {
        when(rabbitAdmin.send(eq(HttpMethod.DELETE), any(), isNull(), any())).thenReturn(ResponseEntity.noContent().build());

        mvc.perform(delete("/api/rabbitmq/bindings").with(user(ALL_SCOPES, "ADMINISTRADOR"))
                        .param("exchange", "demo.eventos").param("queue", "demo.cola").param("routingKey", "pedido.#"))
                .andExpect(status().isNoContent());

        @SuppressWarnings("unchecked")
        ArgumentCaptor<Function<UriBuilder, URI>> uri = ArgumentCaptor.forClass(Function.class);
        verify(rabbitAdmin).send(eq(HttpMethod.DELETE), uri.capture(), isNull(), any());
        URI target = uri.getValue().apply(new DefaultUriBuilderFactory("http://rabbit-admin:8083").builder());
        assertThat(target.toString()).isEqualTo(
                "http://rabbit-admin:8083/api/rabbitmq/bindings?exchange=demo.eventos&queue=demo.cola&routingKey=pedido.%23");
    }
}
