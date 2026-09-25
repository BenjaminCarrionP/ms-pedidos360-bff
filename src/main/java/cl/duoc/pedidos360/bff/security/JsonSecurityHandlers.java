package cl.duoc.pedidos360.bff.security;

import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;
import org.springframework.http.HttpStatus;
import org.springframework.http.MediaType;
import org.springframework.security.core.AuthenticationException;
import org.springframework.security.oauth2.server.resource.web.BearerTokenAuthenticationEntryPoint;
import org.springframework.security.oauth2.server.resource.web.access.BearerTokenAccessDeniedHandler;
import org.springframework.security.web.AuthenticationEntryPoint;
import org.springframework.security.web.access.AccessDeniedHandler;
import org.springframework.security.access.AccessDeniedException;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.time.Instant;

/**
 * Respuestas JSON coherentes para los errores de seguridad:
 * <ul>
 *   <li>401 Unauthorized: sin token, token mal formado, firma inválida, expirado, issuer o audience incorrectos.</li>
 *   <li>403 Forbidden: token válido pero sin el rol o scope que exige el endpoint.</li>
 * </ul>
 * Se delega primero en los handlers estándar para conservar el header WWW-Authenticate (RFC 6750).
 */
public final class JsonSecurityHandlers {

    private JsonSecurityHandlers() {
    }

    public static AuthenticationEntryPoint unauthorized() {
        BearerTokenAuthenticationEntryPoint standard = new BearerTokenAuthenticationEntryPoint();
        return (request, response, ex) -> {
            standard.commence(request, response, ex);
            write(response, request, HttpStatus.UNAUTHORIZED, describe(request, ex));
        };
    }

    public static AccessDeniedHandler forbidden() {
        BearerTokenAccessDeniedHandler standard = new BearerTokenAccessDeniedHandler();
        return (request, response, ex) -> {
            standard.handle(request, response, ex);
            write(response, request, HttpStatus.FORBIDDEN, forbiddenMessage(ex));
        };
    }

    private static String describe(HttpServletRequest request, AuthenticationException ex) {
        String header = request.getHeader("Authorization");
        if (header == null || !header.startsWith("Bearer ")) {
            return "Falta el access token (header Authorization: Bearer <token>)";
        }
        return "Token inválido: " + ex.getMessage();
    }

    private static String forbiddenMessage(AccessDeniedException ex) {
        String message = ex.getMessage();
        if (message == null || message.isBlank() || message.equals("Access Denied")) {
            return "El token es válido, pero el usuario no tiene el rol o scope requerido para esta operación";
        }
        return message;
    }

    static void write(HttpServletResponse response, HttpServletRequest request, HttpStatus status, String message)
            throws IOException {
        response.setStatus(status.value());
        response.setContentType(MediaType.APPLICATION_JSON_VALUE);
        response.setCharacterEncoding(StandardCharsets.UTF_8.name());
        String body = "{\"timestamp\":\"" + Instant.now() + "\",\"status\":" + status.value()
                + ",\"error\":\"" + status.getReasonPhrase() + "\",\"message\":\"" + escape(message)
                + "\",\"path\":\"" + escape(request.getRequestURI()) + "\"}";
        response.getWriter().write(body);
    }

    private static String escape(String value) {
        return value == null ? "" : value.replace("\\", "\\\\").replace("\"", "\\\"").replace("\n", " ");
    }
}
