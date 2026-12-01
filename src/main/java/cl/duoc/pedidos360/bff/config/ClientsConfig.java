package cl.duoc.pedidos360.bff.config;

import cl.duoc.pedidos360.bff.client.DownstreamClient;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.http.client.JdkClientHttpRequestFactory;
import org.springframework.web.client.RestClient;

import java.net.http.HttpClient;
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

    @Bean
    DownstreamClient kafkaAdminClient(RestClient.Builder builder, BffProperties props) {
        return new DownstreamClient("kafka-admin", build(builder, props.kafkaAdminUrl()));
    }

    @Bean
    DownstreamClient reportingClient(RestClient.Builder builder, BffProperties props) {
        return new DownstreamClient("reporting", build(builder, props.reportingUrl()));
    }

    @Bean
    DownstreamClient auditClient(RestClient.Builder builder, BffProperties props) {
        return new DownstreamClient("audit", build(builder, props.auditUrl()));
    }

    /**
     * Cliente HTTP de Java 11+ (java.net.http.HttpClient). No se usa SimpleClientHttpRequestFactory porque
     * HttpURLConnection no admite el método PATCH ("Invalid HTTP method: PATCH"), que el BFF necesita para
     * cambiar el estado de un pedido y ajustar stock.
     */
    static RestClient build(RestClient.Builder builder, String baseUrl) {
        HttpClient http = HttpClient.newBuilder().connectTimeout(Duration.ofSeconds(3)).build();
        JdkClientHttpRequestFactory factory = new JdkClientHttpRequestFactory(http);
        factory.setReadTimeout(Duration.ofSeconds(15));
        return builder.clone().baseUrl(baseUrl).requestFactory(factory).build();
    }
}
