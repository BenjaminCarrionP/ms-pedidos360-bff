package cl.duoc.pedidos360.bff.config;

import cl.duoc.pedidos360.bff.client.DownstreamClient;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.http.client.SimpleClientHttpRequestFactory;
import org.springframework.web.client.RestClient;

import java.time.Duration;

/** Clientes hacia los microservicios internos. El BFF no tiene acceso a la base de datos. */
@Configuration
public class ClientsConfig {

    @Bean
    DownstreamClient ordersClient(RestClient.Builder builder, BffProperties props) {
        return new DownstreamClient("orders", build(builder, props.ordersUrl()));
    }

    @Bean
    DownstreamClient catalogClient(RestClient.Builder builder, BffProperties props) {
        return new DownstreamClient("catalog", build(builder, props.catalogUrl()));
    }

    @Bean
    DownstreamClient rabbitAdminClient(RestClient.Builder builder, BffProperties props) {
        return new DownstreamClient("rabbit-admin", build(builder, props.rabbitAdminUrl()));
    }

    private static RestClient build(RestClient.Builder builder, String baseUrl) {
        SimpleClientHttpRequestFactory factory = new SimpleClientHttpRequestFactory();
        factory.setConnectTimeout(Duration.ofSeconds(3));
        factory.setReadTimeout(Duration.ofSeconds(15));
        return builder.clone().baseUrl(baseUrl).requestFactory(factory).build();
    }
}
