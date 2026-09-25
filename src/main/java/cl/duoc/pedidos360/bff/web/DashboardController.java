package cl.duoc.pedidos360.bff.web;

import cl.duoc.pedidos360.bff.client.DownstreamClient;
import cl.duoc.pedidos360.bff.security.Authz;
import cl.duoc.pedidos360.bff.security.CurrentUser;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.http.ResponseEntity;
import org.springframework.security.access.prepost.PreAuthorize;
import org.springframework.security.core.Authentication;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RestController;

import java.util.LinkedHashMap;
import java.util.Map;

/**
 * Resumen distinto por rol (agregación típica de un BFF: combina orders y catalog en una sola respuesta).
 * <ul>
 *   <li>Cliente: solo el resumen de sus propios pedidos.</li>
 *   <li>Operador: resumen de todos los pedidos + alerta de stock bajo.</li>
 *   <li>Administrador: lo anterior + totales del catálogo.</li>
 * </ul>
 */
@RestController
public class DashboardController {

    private final DownstreamClient orders;
    private final DownstreamClient catalog;

    public DashboardController(@Qualifier("ordersClient") DownstreamClient orders,
                               @Qualifier("catalogClient") DownstreamClient catalog) {
        this.orders = orders;
        this.catalog = catalog;
    }

    @GetMapping("/api/dashboard")
    @PreAuthorize(Authz.READ)
    public Map<String, Object> dashboard(Authentication auth) {
        CurrentUser user = CurrentUser.from(auth);
        Map<String, Object> result = new LinkedHashMap<>();
        result.put("role", user.mainRole());
        result.put("user", user.name());

        if (user.isStaff()) {
            result.put("orders", orders.get(b -> b.path("/api/orders/summary").build(), user).getBody());
            result.put("catalog", catalog.get(b -> b.path("/api/catalog/summary").build(), user).getBody());
        } else {
            result.put("orders", orders.get(b -> b.path("/api/orders/summary")
                    .queryParam("customerId", user.id()).build(), user).getBody());
        }
        return result;
    }
}
