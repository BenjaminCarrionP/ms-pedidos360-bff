package cl.duoc.pedidos360.bff.security;

import jakarta.servlet.FilterChain;
import jakarta.servlet.ServletException;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.security.core.Authentication;
import org.springframework.security.core.context.SecurityContextHolder;
import org.springframework.security.oauth2.server.resource.authentication.JwtAuthenticationToken;
import org.springframework.web.filter.OncePerRequestFilter;

import java.io.IOException;

/**
 * Registra en el log cada petición a /api con su resultado y el usuario/roles del token.
 * Sirve como evidencia de que el BFF valida el JWT (401/403/200 por petición).
 */
public class RequestAuditFilter extends OncePerRequestFilter {

    private static final Logger log = LoggerFactory.getLogger("pedidos360.audit");

    @Override
    protected boolean shouldNotFilter(HttpServletRequest request) {
        return !request.getRequestURI().startsWith("/api/");
    }

    @Override
    protected void doFilterInternal(HttpServletRequest request, HttpServletResponse response, FilterChain chain)
            throws ServletException, IOException {
        long start = System.currentTimeMillis();
        try {
            chain.doFilter(request, response);
        } finally {
            Authentication auth = SecurityContextHolder.getContext().getAuthentication();
            String who = "anónimo";
            if (auth instanceof JwtAuthenticationToken jwtAuth) {
                CurrentUser user = CurrentUser.from(jwtAuth.getToken());
                who = user.username() + " roles=" + user.roles() + " scopes=" + user.scopes();
            }
            log.info("{} {} -> {} ({} ms) usuario={}", request.getMethod(), request.getRequestURI(),
                    response.getStatus(), System.currentTimeMillis() - start, who);
        }
    }
}
