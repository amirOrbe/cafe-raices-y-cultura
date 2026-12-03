---
target: "comanda del mesero /mesa/:id"
total_score: 22
max_score: 36
na_heuristics: 10
p0_count: 2
p1_count: 2
target_identity: "file:/Users/amirorbe/dev/personal-projects/cafe-raices-y-cultura/lib/crc_web/live/waiter/order_live.ex"
target_fingerprint: "sha256:9cb29f84910076692c925b539a3701e9ee66ffd8b082b40d1c1416d72243d7f4"
target_path: /Users/amirorbe/dev/personal-projects/cafe-raices-y-cultura/lib/crc_web/live/waiter/order_live.ex
timestamp: 2026-12-03T15-15-44Z
slug: lib-crc-web-live-waiter-order-live-ex
---
# Crítica: comanda del mesero (/mesa/:id)
Method: dual-agent (A: critica-diseno-A · B: critica-detector-B)
Score: 22/36 (61%, aceptable con problemas de uso táctil). Heurística 10 n/a.

## Priority issues
1. [P0] Objetivos táctiles de 24px (−, +, eliminar) y 32px (Extras, Desc.); eliminar borra sin confirmar (order_live.ex:1746). Fix: 44px mínimo, separar eliminar, deshacer. -> adapt
2. [P0] Panel de comanda aplastado en móvil (grid-rows-2, order_live.ex:1197); pie ocupa casi la mitad. Fix: pestañas Menú | Comanda + barra inferior fija. -> layout
3. [P1] Fila sobrecargada (1644-1930): 5 controles + Sin/variantes/persona/nota abiertos. Fix: dos zonas + botón "Más". -> distill
4. [P1] Descuento por línea: formulario aplasta la fila y lo tapa el pie; mismo verde que Servir/Cobrar; cobro no muestra descuentos de línea. -> clarify
5. [P2] Verde sobrecargado; "Confirmar cobro" deshabilitado ilegible. -> colorize

## Detector (B)
side-tab en order_live.ex:1523 (border-l-4, codifica estado: falso positivo parcial). Overlay: 10 hallazgos (contrastes 2.0-3.5:1 en placeholders, badge-info, btn-accent outline; badge-xs 10px; cream-palette). 30 de 45 controles < 44px; 5 inputs sin etiqueta.
