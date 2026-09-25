package cl.duoc.pedidos360.bff.web;

import cl.duoc.pedidos360.bff.client.DownstreamClient;
import cl.duoc.pedidos360.bff.security.Authz;
import cl.duoc.pedidos360.bff.security.CurrentUser;
import jakarta.validation.Valid;
import jakarta.validation.constraints.*;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.http.HttpMethod;
import org.springframework.http.ResponseEntity;
import org.springframework.security.access.prepost.PreAuthorize;
import org.springframework.security.core.Authentication;
import org.springframework.web.bind.annotation.*;

import java.math.BigDecimal;

/**
 * Catálogo expuesto al frontend.
 * <ul>
 *   <li>Ver productos: todos los roles (el Cliente los necesita para armar su pedido).</li>
 *   <li>Crear, editar y eliminar productos: solo Administrador.</li>
 *   <li>Ajustar stock: Administrador y Operador.</li>
 * </ul>
 * Los endpoints internos de movimiento de stock (/stock/decrease, /stock/increase) no se exponen.
 */
@RestController
@RequestMapping("/api/catalog")
public class CatalogController {

    public record ProductBody(@NotBlank @Size(max = 40) String sku,
                              @NotBlank @Size(max = 120) String name,
                              @Size(max = 500) String description,
                              @NotNull @DecimalMin(value = "0.0", inclusive = false) BigDecimal price,
                              @NotNull @PositiveOrZero Integer stock,
                              Boolean active) {
    }

    public record StockBody(@NotNull Integer delta, @Size(max = 200) String reason) {
    }

    private final DownstreamClient catalog;

    public CatalogController(@Qualifier("catalogClient") DownstreamClient catalog) {
        this.catalog = catalog;
    }

    @GetMapping("/products")
    @PreAuthorize(Authz.READ)
    public ResponseEntity<Object> list(@RequestParam(defaultValue = "false") boolean onlyActive, Authentication auth) {
        CurrentUser user = CurrentUser.from(auth);
        // El Cliente solo ve productos activos.
        boolean active = onlyActive || !user.isStaff();
        return catalog.get(b -> b.path("/api/catalog/products").queryParam("onlyActive", active).build(), user);
    }

    @GetMapping("/products/{id}")
    @PreAuthorize(Authz.READ)
    public ResponseEntity<Object> get(@PathVariable Long id, Authentication auth) {
        return catalog.get(b -> b.path("/api/catalog/products/{id}").build(id), CurrentUser.from(auth));
    }

    @PostMapping("/products")
    @PreAuthorize(Authz.WRITE_ADMIN)
    public ResponseEntity<Object> create(@Valid @RequestBody ProductBody body, Authentication auth) {
        return catalog.send(HttpMethod.POST, b -> b.path("/api/catalog/products").build(), body, CurrentUser.from(auth));
    }

    @PutMapping("/products/{id}")
    @PreAuthorize(Authz.WRITE_ADMIN)
    public ResponseEntity<Object> update(@PathVariable Long id, @Valid @RequestBody ProductBody body, Authentication auth) {
        return catalog.send(HttpMethod.PUT, b -> b.path("/api/catalog/products/{id}").build(id), body,
                CurrentUser.from(auth));
    }

    @DeleteMapping("/products/{id}")
    @PreAuthorize(Authz.WRITE_ADMIN)
    public ResponseEntity<Object> delete(@PathVariable Long id, Authentication auth) {
        return catalog.send(HttpMethod.DELETE, b -> b.path("/api/catalog/products/{id}").build(id), null,
                CurrentUser.from(auth));
    }

    @PatchMapping("/products/{id}/stock")
    @PreAuthorize(Authz.WRITE_STAFF)
    public ResponseEntity<Object> adjustStock(@PathVariable Long id, @Valid @RequestBody StockBody body,
                                              Authentication auth) {
        return catalog.send(HttpMethod.PATCH, b -> b.path("/api/catalog/products/{id}/stock").build(id), body,
                CurrentUser.from(auth));
    }
}
