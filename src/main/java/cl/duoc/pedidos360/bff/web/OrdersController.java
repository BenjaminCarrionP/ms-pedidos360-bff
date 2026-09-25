package cl.duoc.pedidos360.bff.web;

import cl.duoc.pedidos360.bff.client.DownstreamClient;
import cl.duoc.pedidos360.bff.security.Authz;
import cl.duoc.pedidos360.bff.security.CurrentUser;
import jakarta.validation.Valid;
import jakarta.validation.constraints.*;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.http.HttpMethod;
import org.springframework.http.ResponseEntity;
import org.springframework.security.access.AccessDeniedException;
import org.springframework.security.access.prepost.PreAuthorize;
import org.springframework.security.core.Authentication;
import org.springframework.web.bind.annotation.*;

import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;

/**
 * Pedidos expuestos al frontend.
 * <ul>
 *   <li>Cliente: crea pedidos, ve solo los suyos y puede cancelar los propios mientras estén en CREADO.</li>
 *   <li>Operador y Administrador: ven todos los pedidos y cambian su estado.</li>
 *   <li>Eliminar pedidos: solo Administrador.</li>
 * </ul>
 */
@RestController
@RequestMapping("/api/orders")
public class OrdersController {

    public record OrderItemBody(@NotNull Long productId, @NotNull @Positive @Max(1000) Integer quantity) {
    }

    public record CreateOrderBody(@Size(max = 500) String notes, @NotEmpty List<@Valid OrderItemBody> items) {
    }

    public record StatusBody(@NotBlank String status) {
    }

    private final DownstreamClient orders;

    public OrdersController(@Qualifier("ordersClient") DownstreamClient orders) {
        this.orders = orders;
    }

    @GetMapping
    @PreAuthorize(Authz.READ)
    public ResponseEntity<Object> list(@RequestParam(required = false) String status,
                                       @RequestParam(required = false) String customerId,
                                       Authentication auth) {
        CurrentUser user = CurrentUser.from(auth);
        // El Cliente siempre queda filtrado a sus propios pedidos, aunque intente pedir otro customerId.
        String owner = user.isStaff() ? customerId : user.id();
        return orders.get(b -> b.path("/api/orders")
                .queryParamIfPresent("customerId", Optional.ofNullable(owner))
                .queryParamIfPresent("status", Optional.ofNullable(status))
                .build(), user);
    }

    @GetMapping("/{id}")
    @PreAuthorize(Authz.READ)
    public ResponseEntity<?> get(@PathVariable Long id, Authentication auth) {
        CurrentUser user = CurrentUser.from(auth);
        ResponseEntity<Map<String, Object>> order = orders.getAsMap(b -> b.path("/api/orders/{id}").build(id), user);
        if (order.getStatusCode().is2xxSuccessful()) {
            requireOwnerOrStaff(order.getBody(), user);
        }
        return order;
    }

    @PostMapping
    @PreAuthorize(Authz.WRITE_ANY_ROLE)
    public ResponseEntity<Object> create(@Valid @RequestBody CreateOrderBody body, Authentication auth) {
        CurrentUser user = CurrentUser.from(auth);
        // El dueño del pedido sale del token validado, nunca del cuerpo enviado por el frontend.
        Map<String, Object> request = new LinkedHashMap<>();
        request.put("customerId", user.id());
        request.put("customerName", user.name());
        request.put("customerEmail", user.username());
        request.put("notes", body.notes());
        request.put("items", body.items());
        return orders.send(HttpMethod.POST, b -> b.path("/api/orders").build(), request, user);
    }

    @PatchMapping("/{id}/status")
    @PreAuthorize(Authz.WRITE_ANY_ROLE)
    public ResponseEntity<?> changeStatus(@PathVariable Long id, @Valid @RequestBody StatusBody body,
                                          Authentication auth) {
        CurrentUser user = CurrentUser.from(auth);
        if (!user.isStaff()) {
            ResponseEntity<Map<String, Object>> order = orders.getAsMap(b -> b.path("/api/orders/{id}").build(id), user);
            if (!order.getStatusCode().is2xxSuccessful()) {
                return order;
            }
            requireOwnerOrStaff(order.getBody(), user);
            if (!"CANCELADO".equals(body.status()) || !"CREADO".equals(order.getBody().get("status"))) {
                throw new AccessDeniedException(
                        "Un Cliente solo puede cancelar sus propios pedidos mientras están en estado CREADO");
            }
        }
        Map<String, Object> request = Map.of("status", body.status(), "changedBy", user.username());
        return orders.send(HttpMethod.PATCH, b -> b.path("/api/orders/{id}/status").build(id), request, user);
    }

    @DeleteMapping("/{id}")
    @PreAuthorize(Authz.WRITE_ADMIN)
    public ResponseEntity<Object> delete(@PathVariable Long id, Authentication auth) {
        return orders.send(HttpMethod.DELETE, b -> b.path("/api/orders/{id}").build(id), null, CurrentUser.from(auth));
    }

    private static void requireOwnerOrStaff(Map<String, Object> order, CurrentUser user) {
        if (!user.isStaff() && !Objects.equals(order.get("customerId"), user.id())) {
            throw new AccessDeniedException("Solo puedes acceder a tus propios pedidos");
        }
    }
}
