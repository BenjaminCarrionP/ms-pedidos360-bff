package cl.duoc.pedidos360.bff.config;

import org.springframework.boot.context.properties.ConfigurationProperties;

import java.util.List;

/**
 * Configuración del BFF (se completa desde variables de entorno, ver application.properties).
 *
 * @param issuerUri      emisor esperado en el claim "iss": https://cognito-idp.{region}.amazonaws.com/{userPoolId}
 * @param jwkSetUri      opcional: URL interna del JWKS (local con Keycloak en Docker, donde el issuer público
 *                       http://localhost:8180/... no es alcanzable desde el contenedor). Vacío = se descubre desde el issuer
 * @param clientIds      app clients de Cognito aceptados (claim "client_id" del access token = audiencia)
 * @param allowedOrigins orígenes permitidos por CORS cuando Angular llama directo al BFF (desarrollo local)
 * @param ordersUrl      URL interna de ms-pedidos360-orders
 * @param catalogUrl     URL interna de ms-pedidos360-catalog
 * @param rabbitAdminUrl URL interna de ms-pedidos360-rabbit-admin (administración de RabbitMQ)
 * @param kafkaAdminUrl  URL interna de ms-pedidos360-kafka-admin (administración de Kafka)
 * @param reportingUrl   URL interna de ms-pedidos360-reporting (métricas en tiempo real)
 * @param auditUrl       URL interna de ms-pedidos360-audit (auditoría de eventos)
 */
@ConfigurationProperties(prefix = "pedidos360")
public record BffProperties(String issuerUri, String jwkSetUri, List<String> clientIds, List<String> allowedOrigins,
                            String ordersUrl, String catalogUrl, String rabbitAdminUrl,
                            String kafkaAdminUrl, String reportingUrl, String auditUrl) {
}
