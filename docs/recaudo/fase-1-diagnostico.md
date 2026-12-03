# Control de Presupuesto de Recaudo: Fase 1, diagnóstico de las vistas SAP

Estado: propuesta para revisión, actualizada con el SQL real de las vistas. No hay código todavía.

## 0. Fuentes

El SQL de las dos vistas está versionado en `docs/recaudo/sql/`:

| Archivo | Qué es |
|---|---|
| `vista-1-cartera-pendiente.sql` | Vista 1 original. No se toca: alimenta el Excel actual |
| `vista-2-movimientos-recaudo.sql` | Vista 2 original. No se toca |
| `vista-1-cartera-pendiente-app.sql` | Propuesta de vista nueva para la app (punto 7) |
| `vista-2-movimientos-recaudo-app.sql` | Propuesta de vista nueva para la app (punto 7) |
| `vistas-maestras-app.sql` | Propuesta: ejecutivos, clientes e historial de ejecutivo (`ACRD`) |

Lo que el SQL confirmó de lo que había supuesto:

| Campo | Cómo se calcula |
|---|---|
| Vista 1 `SaldoAbierto` | `JDT1.BalDueDeb - BalDueCred`, solo líneas con saldo redondeado a 2 decimales distinto de 0 |
| Vista 1 `ImporteOriginal` | `JDT1.Debit - Credit` de la línea |
| Vista 1 `EjecutivoComercial` | `OSLP.SlpName` por `OCRD.SlpCode`: el ejecutivo **actual** del cliente |
| Vista 2 origen | `ITR1` + `OITR` (solo `Canceled = 'N'`) + `JDT1` + `OCRD` (solo clientes) |
| Vista 2 `FechaRecaudo` | `OITR.ReconDate` |
| Vista 2 `ValorRecaudado` | `ABS(ITR1.ReconSum)` con el signo de la línea contable: débito positivo, crédito negativo. No usa `IsCredit` |
| Vista 2 `EsRecibo` | `Y` si alguna línea de `ITR1` en la misma conciliación tiene `SrcObjTyp = '24'` |

## 0.1 Hallazgos del SQL

**Vista 1**

1. **El ejecutivo es el actual del cliente y llega solo el nombre.** El `IFNULL(..., 'SIN EJECUTIVO')` casi nunca aplica: en B1 un cliente sin ejecutivo tiene `SlpCode = -1`, que sí existe en `OSLP` con un nombre tipo "-Ningún empleado del departamento de ventas-". La app tiene que tratar `-1` como "sin ejecutivo".
2. **Un documento puede salir en varias filas y no es duplicado.** Una factura con condición de pago a cuotas genera una línea en `JDT1` por cuota, cada una con su vencimiento. `ClaveUnica` es distinta; `Documento` se repite. Para contar documentos se agrupa por `(ObjType, DocEntry)`, nunca por `Documento`.
3. **"Saldo inicial" tapa otros tipos.** Todo lo que no sea 13, 14, 24 o 30 y no encuentre serie queda como "Saldo inicial": facturas de anticipo (203), pagos efectuados a clientes (46), etc. Para esos tipos `Documento` es el número del asiento, no el del documento. La vista para la app lo corrige.
4. **`SaldoAbierto` no es "saldo vencido".** El comentario del Excel lo llama así, pero trae vencido, vigente y saldos a favor. En la app se llama saldo abierto.
5. **`DiasVencidos`** es positivo si está vencido, negativo si falta para vencer y 0 si vence hoy. Se calcula con la fecha del servidor HANA en el momento de la consulta.
6. **Sin filtro de cuenta.** Entra toda línea cuyo `ShortName` es un cliente, sea la cuenta de cartera, la de anticipos o cualquier otra asociada.
7. **`SemanaSugerida` en detalle:**
   - Semanas de lunes a domingo dentro del mes en curso (`WEEKDAY` de HANA da 0 para lunes).
   - La semana 1 va del día 1 al primer domingo. Si el mes empieza en domingo, la semana 1 tiene un solo día. Puede existir "Semana 6".
   - Todo lo que tenía fecha estimada antes del mes cae en "Semana 1". La semana 1 arrastra todo el atraso acumulado, de cualquier antigüedad.
   - "Sin Vencer" significa fecha estimada después de fin de mes. Puede incluir documentos que ya vencieron: uno que vence el 25 tiene fecha estimada el 4 del mes siguiente. En la app se muestra como "Después de este mes".
   - Los saldos a favor también reciben semana. La planeación los excluye.
   - Como texto, ordena mal. La app guarda además un orden numérico (1 a 6, y 99 para después del mes).
   - Es fácil de replicar en PHP con la fecha de corte. Propuesta: la app la calcula también y en cada sincronización la compara con la de SAP. Si una fila no coincide, queda registrado en la sincronización. Con eso el análisis histórico es reproducible sin dejar de respetar el valor de SAP.

**Vista 2**

8. **Solo entra el lado del cliente.** Una compensación cliente-proveedor trae solo la línea del cliente. Por eso una conciliación no siempre suma cero en la vista.
9. **El signo viene de la línea contable.** Factura positiva, recibo negativo, nota crédito negativa. Recaudo de una línea de recibo = `-ValorRecaudado`.
10. **`ObjType` y `EsRecibo` salen de columnas distintas.** `ObjType` es `JDT1.TransType`; `EsRecibo` mira `ITR1.SrcObjTyp`. Deberían coincidir; la Fase 2 lo verifica.
11. **`EsRecibo = 'Y'` marca toda la conciliación**, incluidas las líneas de facturas y notas crédito. Confirmado.
12. **Recibos anulados (riesgo alto).** En B1, al anular un recibo de caja se anula su conciliación original (sale de la vista por el filtro `Canceled = 'N'`) y se crea una conciliación nueva entre el asiento del recibo y el asiento de anulación. Ese asiento de anulación también es `TransType 24`. La conciliación nueva entra a la vista con `EsRecibo = 'Y'` y con la línea original del recibo en negativo. Una regla de "sumar líneas 24 negativas" contaría como recaudo un recibo anulado. La vista para la app trae `ReciboAnulado` (`ORCT.Canceled`) para excluirlo. Hay que confirmarlo con un recibo anulado real.
13. **Faltan campos para controlar.** No hay `LineSeq` (llave real de `ITR1`), ni el importe de la línea (para el tope en conciliaciones por partes), ni la fecha del recibo, ni el tipo de conciliación.
14. **Una conciliación anulada desaparece.** Por el filtro `Canceled = 'N'`, la app no puede distinguir entre "se anuló" y "no se leyó". La vista para la app quita el filtro y trae el estado.

**Decidido: módulo dentro de GestProy.** El recaudo se construye como un módulo nuevo de esta app, al lado del de proyectos. Se reutilizan autenticación (Fortify), roles y permisos (spatie, con los enums `Role` y `Permission`), `audit_logs`, el layout de Flux y el calendario de festivos de Colombia. Lo propio del módulo va separado:

- Código en `app/Services/Collection`, `app/Services/Sap`, `app/Models/Collection` y vistas en `resources/views/pages/collection`.
- Rutas en `routes/collection.php` con prefijo `/recaudo`.
- Permisos con prefijo `collection.*` y roles nuevos para el módulo (director financiero, director comercial, ejecutivo, analista de cartera). Un usuario de proyectos no ve nada de recaudo si no tiene esos permisos.
- Tablas con los nombres del punto 8; ninguna choca con las de proyectos.
- La conexión a HANA va como una conexión aparte en `config/database.php`, de solo lectura, y solo la usan los servicios `Sap*`.

---

## 1. ¿Qué nos da la Vista 1 (cartera pendiente)?

Una foto del momento de la consulta: cada línea contable de cliente que todavía tiene saldo abierto.

Sirve para:

- Cartera total, vencida, vigente y saldos a favor a la fecha de sincronización.
- Cartera por ejecutivo, cliente, documento y tipo de documento.
- Antigüedad (`DiasVencidos`) y planeación semanal (`SemanaSugerida`, `FechaEstimadaRecaudo`).

No sirve para:

- **Medir recaudo.** Un documento pagado completo desaparece de la vista. No deja rastro.
- **Reconstruir la cartera de una fecha pasada.** `DiasVencidos` y `SemanaSugerida` se calculan con la fecha de hoy. Si no guardamos fotos diarias, el histórico se pierde.
- **Atribución histórica.** El ejecutivo que trae es el actual del cliente.

Clasificación propuesta, calculada en Laravel con una fecha de corte explícita:

| Categoría | Regla |
|---|---|
| Vencida | `SaldoAbierto > 0` y `FechaVencimiento < corte` |
| Vigente | `SaldoAbierto > 0` y `FechaVencimiento >= corte` |
| Saldo a favor | `SaldoAbierto < 0` |
| Sin saldo | `SaldoAbierto = 0`, se descarta |

La misma clasificación se puede correr contra `FechaEstimadaRecaudo` en vez de `FechaVencimiento`. Las dos van separadas en pantalla, nunca mezcladas.

Ojo con los saldos a favor: casi siempre son pagos a cuenta o notas crédito sin aplicar. Cuando se concilien más adelante van a generar movimientos en la Vista 2 con fecha de conciliación posterior a la entrada real del dinero. Esto pega directo en el cálculo del recaudo (punto 4).

`SemanaSugerida`: se guarda tal cual llega, junto con la fecha de corte. Cómo se calcula y sus particularidades están en el hallazgo 7 del punto 0.1.

## 2. ¿Qué nos da la Vista 2 (movimientos de conciliación)?

Cada fila es una **línea de una conciliación**, no un pago. Una conciliación típica de un recibo de caja que paga una factura tiene dos filas:

| ReconNum | ClaveUnica | ObjType | ValorRecaudado | EsRecibo |
|---|---|---|---|---|
| 5001 | 800-1 (factura) | 13 | +1.000.000 | Y |
| 5001 | 950-1 (recibo) | 24 | -1.000.000 | Y |

Consecuencias:

- `SUM(ValorRecaudado)` de una conciliación da cero o casi cero. Sumar todo no mide nada.
- Sumar el valor absoluto duplica el recaudo.
- `EsRecibo = 'Y'` marca la conciliación completa, incluidas las filas de la factura. Sumar todas las filas con `Y` también duplica.

Casos que hay que distinguir:

| Caso | Cómo se ve en la Vista 2 | ¿Es recaudo? |
|---|---|---|
| Recibo paga una factura | 1 línea 24 + 1 línea 13 | Sí, el valor de la línea 24 |
| Recibo paga varias facturas | 1 línea 24 + N líneas 13 | Sí, una sola vez, la línea 24 |
| Pago parcial | Igual, con valor menor al de la factura | Sí, el valor conciliado |
| Pago a cuenta todavía sin aplicar | No sale en la Vista 2. Sale en la Vista 1 como saldo a favor tipo 24 | Entró dinero, pero con la regla por fecha de conciliación no cuenta hasta que se aplique |
| Pago a cuenta conciliado después | Línea 24 en una conciliación con fecha posterior al pago | Sí, pero la fecha de entrada del dinero es otra (ver 4) |
| Un pago a cuenta conciliado en varias partes | La misma `ClaveUnica` del recibo en varias `ReconNum` | Sí, una vez por conciliación, sin pasarse del valor del recibo |
| Nota crédito contra factura | Líneas 14 y 13, `EsRecibo = N` | No |
| Asiento manual contra factura | Líneas 30 y 13, `EsRecibo = N` | No, salvo que finanzas diga otra cosa |
| Recibo + nota crédito + factura en la misma conciliación | Líneas 24, 14 y 13, `EsRecibo = Y` | Solo la parte de la línea 24 |
| Anticipo (factura de anticipo 203) | Recibo contra 203, luego 203 contra 13 | El recibo sí; la segunda conciliación no |
| Anulación del recibo | La conciliación original queda `Canceled = 'Y'` y sale de la vista; aparece una nueva entre el recibo y su asiento de anulación, las dos líneas tipo 24 | No. Pero la línea del recibo sale negativa con `EsRecibo = Y`. Ver hallazgo 12 |
| Retenciones (retefuente, reteIVA, reteICA) | La línea del recibo contra el cliente va por el bruto | Hay que decidir si la retención cuenta como recaudo |

## 3. ¿Cómo se relacionan las dos vistas?

```mermaid
erDiagram
    CLIENTE ||--o{ CARTERA_V1 : "CodigoSN"
    CLIENTE ||--o{ CONCILIACION_V2 : "CodigoSN"
    CARTERA_V1 |o--o{ CONCILIACION_V2 : "ClaveUnica (opcional)"
    CONCILIACION ||--|{ CONCILIACION_V2 : "ReconNum"
```

- `CodigoSN` une clientes en ambas vistas. Es la relación confiable.
- `ClaveUnica` une una línea de cartera con sus conciliaciones, pero solo mientras esa línea tenga saldo. Una factura pagada completa ya no está en la Vista 1. Por eso la relación es opcional y nunca se usa un `INNER JOIN` para el recaudo.
- `ReconNum` agrupa las líneas de una misma conciliación.
- Una `ClaveUnica` puede salir en varias `ReconNum` (pagos parciales, pagos a cuenta aplicados por partes). No sirve sola como llave.

Llave de la Vista 2: la real de SAP es `ITR1 (ReconNum, LineSeq)` y la vista para la app la trae. Con la vista original toca usar `(ReconNum, ClaveUnica)`, y la Fase 2 verifica que no tenga repetidos.

## 4. ¿Cómo identificar correctamente el recaudo?

Regla propuesta, versión 1, para validar con datos reales en la Fase 2:

> El recaudo de un período es la suma de `-ValorRecaudado` de las líneas de la Vista 2 con `ObjType = 24` y `ValorRecaudado < 0` (el lado crédito del recibo), en conciliaciones vigentes, de recibos no anulados, con fecha de referencia dentro del período.

En SQL sobre la vista para la app, para que se entienda exacto:

```sql
SELECT SUM(-"ValorRecaudado")
FROM VW_MOVIMIENTOS_RECAUDO_APP
WHERE "ObjType" = 24
  AND "ValorRecaudado" < 0
  AND "ConciliacionAnulada" = 'N'
  AND IFNULL("ReciboAnulado", 'N') = 'N'
  AND "FechaRecaudo" BETWEEN :inicio AND :fin;
```

En la app no se calcula así de una vez: cada línea pasa por el clasificador y queda en `collection_entries` incluida o excluida con su motivo. Reglas, en orden:

| # | Regla | Si no se cumple |
|---|---|---|
| R1 | `ObjType = 24` | Excluida: "no es recibo" (factura, nota crédito, asiento, anticipo) |
| R2 | `ValorRecaudado < 0` | Excluida: "lado débito del recibo" (asiento de anulación u otro débito tipo 24) |
| R3 | Conciliación vigente | Excluida: "conciliación anulada" |
| R4 | Recibo no anulado | Excluida: "recibo anulado" |
| R5 | Lo contado del mismo recibo en todas sus conciliaciones no pasa de `ABS(ImporteLinea)` | En revisión: no entra al indicador hasta que alguien la resuelva |
| R6 | Cliente existe y es tipo C | Ya lo garantiza la vista |

Con esto, un recibo que paga 10 facturas cuenta una vez (R1), una nota crédito nunca cuenta (R1), y un recibo anulado no cuenta ni por su conciliación original (R3) ni por la de anulación (R4). Cada valor queda con la regla y la versión que lo decidió. Desde el dashboard se llega hasta la línea SAP.

Con la vista original, sin `ReciboAnulado`, R4 no se puede aplicar. Por eso la regla definitiva depende de que se apruebe la vista para la app.

Dos decisiones de negocio que cambian el número:

- **Fecha del recaudo.** La regla base usa `FechaRecaudo` (fecha de conciliación). Un pago a cuenta que entra el 28 de marzo y se concilia el 3 de abril queda en abril, y uno que nunca se aplica no cuenta nunca. La vista para la app trae `FechaRecibo` (`ORCT.DocDate`), así que la app puede medir con cualquiera de las dos. Hay que elegir.
- **Retenciones y descuentos.** ¿El recaudo es el bruto aplicado a la factura o el neto que entró al banco?

## 5. Riesgos de duplicidad o doble conteo

| Riesgo | Causa | Control |
|---|---|---|
| Doble conteo factura + recibo | Sumar todas las líneas de una conciliación con `EsRecibo = Y` | Solo contar líneas `ObjType = 24` |
| Recaudo neto en cero | Sumar `ValorRecaudado` con signo | Contar solo el lado del recibo, en valor absoluto |
| Mismo recibo en varias conciliaciones | Pago a cuenta aplicado por partes | Llave `(ReconNum, ClaveUnica)` y tope por recibo |
| Recaudo inflado por anulaciones | La conciliación de anulación trae la línea del recibo en negativo con `EsRecibo = Y` | R4: excluir recibos con `ReciboAnulado = 'Y'` |
| Recaudos que "desaparecen" | La vista original filtra `Canceled = 'N'`; la conciliación anulada ya no sale | La vista para la app trae el estado. Mientras se use la original, la sincronización marca como anuladas las filas que faltan en la ventana, sin borrar |
| Documentos contados dos veces en cartera | Facturas a cuotas: varias líneas, mismo `Documento` | Contar documentos por `(ObjType, DocEntry)`; sumar saldos por `ClaveUnica` |
| Cambia un mes ya cerrado | Anulación o conciliación tardía con fecha vieja | Cierre de período: lo cerrado queda congelado y la novedad sale como ajuste en el mes en que se detecta |
| Join uno a muchos | Unir V2 con V1 o con clientes antes de agrupar | Agrupar primero, unir después. Pruebas que comparan totales contra SAP |
| Sincronizaciones repetidas | Reintentos, ejecuciones manuales simultáneas | Upsert por llave natural, lock por fuente, hash de fila |
| Nombre de ejecutivo como llave | Renombres o dos ejecutivos con el mismo nombre | Usar `SlpCode` |

## 6. ¿Cómo se atribuye el recaudo a los ejecutivos?

La Vista 2 no trae ejecutivo, y el de la Vista 1 es el actual del cliente. Si un cliente cambió de ejecutivo en junio, todo su recaudo de enero a mayo se le asignaría al nuevo. Eso no lo vamos a asumir.

Hay dos criterios posibles. Es decisión de la dirección comercial:

**A. Por cliente en la fecha del recaudo.** El recaudo es del ejecutivo que tenía el cliente ese día.
- Para el histórico existe `ACRD`, la tabla de historial de cambios de socios de negocio de SAP. Trae `SlpCode` por versión con su fecha de actualización. Con eso se llena `commercial_assignments_history` hacia atrás.
- Desde la salida a producción, la sincronización diaria de clientes registra cada cambio de `SlpCode`.

**B. Por documento pagado.** El recaudo es del ejecutivo del documento (`OINV.SlpCode`, `ODPI.SlpCode`). Es más fino, pero cuando un recibo paga facturas de dos ejecutivos hay que repartir el valor del recibo según lo aplicado a cada factura dentro de la conciliación. Requiere agregar el ejecutivo del documento origen a la Vista 2.

Mi recomendación: **A**, con `ACRD` para el histórico. Es más simple, se puede auditar y es coherente con cómo se asigna el presupuesto (por ejecutivo, no por factura). Cada recaudo guarda cómo se atribuyó (`acrd`, `historial_local`, `actual_sin_historial`) para que se vea cuál es dudoso.

## 7. Campos adicionales que conviene agregar

Las propuestas están escritas como SQL completo en `docs/recaudo/sql/*-app.sql`, con cada cambio marcado y comentado. Son **vistas nuevas**: las originales siguen igual porque alimentan el Excel. Ninguna escribe en SAP. No se crean en HANA hasta que se aprueben.

**Vista 2 para la app** (`vista-2-movimientos-recaudo-app.sql`):

| Campo | Origen | Para qué |
|---|---|---|
| `LineSeq` | `ITR1.LineSeq` | Llave real de la línea de conciliación |
| `ConciliacionAnulada` | `OITR.Canceled`, quitando el filtro | La anulación se ve, no se infiere |
| `TipoConciliacion` | `OITR.ReconType` | Clasificar y revisar casos raros |
| `FechaCreacionConciliacion` | `OITR.CreateDate` | Marca de agua para la carga incremental |
| `NumeroRecibo`, `FechaRecibo`, `ReciboAnulado` | `ORCT` para líneas tipo 24 | Fecha real del dinero y regla R4 |
| `ImporteLinea` | `JDT1.Debit - Credit` | Tope de la regla R5 |
| `ValorConciliado`, `IsCredit` | `ITR1.ReconSum`, `ITR1.IsCredit` | Control del signo |
| `Cuenta` | `JDT1.Account` | Separar cartera de anticipos |
| `SlpCodeActual` | `OCRD.SlpCode` | Solo control, no atribución |

**Vista 1 para la app** (`vista-1-cartera-pendiente-app.sql`):

| Campo o cambio | Para qué |
|---|---|
| `SlpCode` | Llave numérica del ejecutivo |
| `Cuenta` | Saber si es cartera, anticipo u otra cuenta |
| `FechaCorte` | La fecha con que SAP calculó días y semana, en cada fila |
| Facturas de anticipo (`ODPI`) | Hoy salen como "Saldo inicial" con número de asiento |
| `Otro tipo <n>` en vez de "Saldo inicial" | No esconder tipos no contemplados |
| `MonedaSN`, `SaldoAbiertoME` | Solo si hay clientes en moneda extranjera |

**Vistas maestras** (`vistas-maestras-app.sql`): ejecutivos (`OSLP`), clientes (`OCRD`) e historial de ejecutivo por cliente (`ACRD`).

**Retenciones.** Si finanzas decide que el recaudo es neto de retenciones, hay que agregar el detalle de retenciones del recibo. No lo incluí todavía porque depende de esa respuesta y de cómo estén configuradas en esta base.

**Si se elige la atribución B** (por documento), hay que agregar a la Vista 2 el `SlpCode` del documento origen (`OINV`, `ODPI`).

## 8. Estructura PostgreSQL

Tres capas: datos SAP tal cual llegan, recaudo clasificado y datos administrativos. Montos en `numeric(21,6)` como en HANA; se redondea solo al mostrar.

```mermaid
erDiagram
    sap_sync_runs ||--o{ sap_sync_errors : tiene
    sap_commercial_executives ||--o{ sap_customers : "slp actual"
    sap_customers ||--o{ commercial_assignments_history : historial
    sap_customers ||--o{ sap_open_receivables : cartera
    sap_open_receivables ||--o{ sap_receivable_snapshots : "foto diaria"
    sap_customers ||--o{ sap_reconciliation_movements : conciliaciones
    sap_reconciliation_movements ||--o| collection_entries : clasifica
    sap_commercial_executives ||--o{ collection_entries : atribuido
    collection_budgets ||--|{ collection_budget_details : detalle
    sap_commercial_executives ||--o{ collection_budget_details : meta
    collection_budget_details ||--o{ budget_adjustments : ajustes
    budget_adjustments ||--o| budget_approvals : aprobacion
    collection_period_closes ||--o{ collection_entries : congela
```

### Datos SAP

| Tabla | Llave natural | Notas |
|---|---|---|
| `sap_commercial_executives` | `slp_code` | Nombre, activo, `synced_at` |
| `sap_customers` | `card_code` | Nombre, `slp_code` actual, `synced_at` |
| `commercial_assignments_history` | `card_code` + vigencia | `slp_code`, `valid_from`, `valid_to`, `source` (`acrd`, `sync`, `manual`). Exclusion constraint con `btree_gist` para que no se crucen vigencias |
| `sap_open_receivables` | `(trans_id, line_id)` | Estado actual. Todos los campos de la Vista 1 tal cual, más `first_seen_run_id`, `last_seen_run_id`, `row_hash`, `closed_at` (cuando deja de salir en la vista). No se borra |
| `sap_receivable_snapshots` | `(snapshot_date, trans_id, line_id)` | Foto diaria de saldo, días vencidos, semana sugerida y ejecutivo. Particionada por mes. Da la evolución de cartera y de la planeación |
| `sap_reconciliation_movements` | `(recon_num, trans_id, line_id)`, o `(recon_num, line_seq)` si se agrega | Campos de la Vista 2 tal cual, más `sap_status` (`vigente`, `anulada`), `cancel_detected_at`, `row_hash`, `first_seen_run_id`, `last_seen_run_id` |
| `sap_sync_runs` (el `sap_sync_logs` del enunciado) | `id` | Fuente, inicio, fin, estado, corte, leídos, nuevos, actualizados, sin cambio, marcados como faltantes, errores, usuario que lo lanzó |
| `sap_sync_errors` | `id` | Fila rechazada con su payload y el motivo. Separada para no inflar la de ejecuciones |

### Recaudo clasificado

| Tabla | Para qué |
|---|---|
| `sap_document_types` | Catálogo `ObjType` → nombre y si puede ser recaudo (24 sí, 13/14/30/203 no). Editable por administración |
| `collection_entries` | Una fila por línea de la Vista 2 evaluada: monto, fecha de referencia, `slp_code` atribuido, método de atribución, `included` sí o no, regla y versión de la regla, motivo de exclusión, período. Es lo que lee el motor de cálculo y lo que se ve al bajar al detalle |
| `collection_period_closes` | Año, mes, quién cerró, cuándo, totales congelados. Después del cierre, una novedad de SAP para ese mes entra como ajuste en el período abierto, con referencia al original |

`collection_entries` se puede regenerar completa desde `sap_reconciliation_movements` para los períodos abiertos. Eso permite cambiar la regla sin recargar SAP.

### Datos administrativos

| Tabla | Notas |
|---|---|
| `users`, `roles`, `permissions` | Ya existen (Fortify + spatie). Se agregan permisos del módulo |
| `user_executive_links` | Une un usuario con su `slp_code`. Un ejecutivo ve solo lo suyo; un director, su equipo |
| `collection_budgets` | Cabecera por año y versión: estado (`borrador`, `aprobado`, `cerrado`), versión, `lock_version`. Copiar un año anterior crea una versión nueva |
| `collection_budget_details` | `(budget_id, year, month, slp_code)` único. `initial_amount`, `current_amount`, `lock_version`. Check `>= 0` |
| `budget_adjustments` | Valor anterior, nuevo, diferencia (columna generada), motivo obligatorio, estado, solicitante, fecha. Los masivos comparten un `batch_id` |
| `budget_approvals` | Aprobación o rechazo de un presupuesto completo o de un ajuste: quién, cuándo, comentario |
| `audit_logs` | Ya existe. Se reutiliza para cambios de configuración, sincronizaciones manuales y exportaciones |
| `system_settings` | Clave/valor tipado: días de ventana de resincronización, horario, umbrales, regla activa |

Concurrencia: cada detalle de presupuesto lleva `lock_version`. El `UPDATE ... WHERE id = ? AND lock_version = ?` que afecta cero filas significa que otro usuario cambió el valor; se avisa y no se sobrescribe.

Lo que **no** propongo crear: tablas de clientes o documentos duplicadas para cada módulo, ni una tabla de recaudo por ejecutivo precalculada. Con `collection_entries` indexada por `(period, slp_code)` el agregado es barato.

## 9. Integración con SAP

```mermaid
flowchart LR
    subgraph SAP["SAP Business One / HANA"]
        V1[Vista 1 cartera]
        V2[Vista 2 conciliaciones]
        M[Vistas maestras OSLP OCRD ACRD]
    end
    subgraph App["Laravel"]
        S[Scheduler] --> Q[(Redis queue)]
        Q --> J1[SyncOpenReceivablesJob]
        Q --> J2[SyncReconciliationsJob]
        Q --> J3[SyncMasterDataJob]
        J2 --> C[CollectionClassifier]
        C --> E[CollectionCalculationService]
        E --> UI[Livewire dashboards]
    end
    V1 -- solo lectura --> J1
    V2 -- solo lectura --> J2
    M -- solo lectura --> J3
    J1 & J2 & J3 --> PG[(PostgreSQL)]
    C --> PG
    E --> PG
```

**Conexión.** Usuario HANA de solo lectura con `SELECT` únicamente sobre las vistas, por ODBC (driver HANA en el servidor). Es lo más eficiente para lotes grandes. Si TI no permite acceso a la base, la alternativa es el endpoint `SQLQueries` del Service Layer, que también es de solo lectura. La credencial va en el `.env` del servidor, nunca en el repo ni en la base.

**Vista 1, carga completa.** Es una foto, así que cada ejecución la lee entera por lotes, hace upsert por `(trans_id, line_id)`, guarda la foto del día y marca `closed_at` en las líneas que ya no salen. Nada se borra.

**Vista 2, carga incremental con ventana.** Lee las conciliaciones de los últimos N días (60 por defecto, configurable) más todo lo nuevo desde la última marca de agua.
- Si se agrega `Canceled` a la vista, la anulación llega como un cambio de estado. Es lo ideal.
- Si no, una fila de la ventana que ya no aparece se marca `anulada` con la fecha en que se detectó. Una vez a la semana se corre una ventana más larga.

**Idempotencia.** Upsert por llave natural, `row_hash` para contar "actualizados" solo cuando algo cambió, `Cache::lock` por fuente para que dos ejecuciones no se crucen. Reintentos con backoff en el job; la ejecución queda en `sap_sync_runs` con su estado.

**Orden.** Maestros, luego Vista 1, luego Vista 2, luego clasificación. La clasificación solo toca períodos abiertos.

Servicios:

| Servicio | Responsabilidad |
|---|---|
| `SapConnection` | Conexión, lectura por lotes, timeouts |
| `SapOpenReceivablesService` | Vista 1: normaliza, valida, upsert, fotos, cierres |
| `SapReconciliationService` | Vista 2: ventana, upsert, detección de anulaciones |
| `SapMasterDataService` | Ejecutivos, clientes, historial de asignaciones |
| `SapIntegrationManager` | Orquesta, bloquea, registra la ejecución |
| `CollectionClassifier` | Aplica la regla versionada y llena `collection_entries` |
| `ExecutiveAttributionService` | Resuelve el ejecutivo por cliente y fecha |
| `CollectionCalculationService` | Indicadores. Puro: recibe filtros, devuelve números |
| `BudgetManagementService` | Presupuestos, ajustes, aprobaciones, concurrencia |

`QUEUE_CONNECTION` hoy está en `database`. Para este módulo propongo Redis y un worker dedicado a la cola `sap`.

## 10. Motor de cálculo presupuestal

Todo sale de `collection_entries` con `included = true`. Nunca de la Vista 2 en bruto.

| Indicador | Fórmula | Si no se puede calcular |
|---|---|---|
| Cumplimiento | recaudo válido / presupuesto × 100 | `null` si el presupuesto es 0 o no existe. Se muestra "sin meta", no 0 % |
| Saldo pendiente | presupuesto − recaudo válido | Mínimo 0 en la tarjeta; el sobrecumplimiento se muestra aparte |
| Desviación | recaudo válido − presupuesto | Puede ser negativa |
| % cartera vencida | vencida / cartera total positiva × 100 | `null` si no hay cartera. Los saldos a favor no restan |
| Participación del ejecutivo | recaudo del ejecutivo / recaudo total × 100 | `null` si el total es 0 |
| Variación | (actual − anterior) / anterior × 100 | `null` si el anterior es 0 |
| Proyección al cierre | recaudo a la fecha / días hábiles transcurridos × días hábiles del mes | Usa el calendario de festivos de Colombia que ya existe en `App\Support\Calendar` |

Fechas, cada una en su indicador y nunca mezcladas:

| Fecha | Se usa en |
|---|---|
| Contabilización | Antigüedad desde emisión, análisis de facturación |
| Vencimiento | Clasificación vencida / vigente |
| Estimada de recaudo | Planeación semanal |
| Conciliación (o del recibo, si se decide) | Recaudo y cumplimiento del período |
| Sincronización | Fecha de corte de la cartera; se muestra siempre en pantalla |

Cada número del dashboard se calcula con una consulta que se puede repetir sobre el detalle: el total de la tarjeta es exactamente la suma de las filas que se ven al hacer clic. Hay una prueba automática para eso.

## 11. Lo que necesito validar con finanzas

Decisiones:

1. ¿El recaudo del mes se mide por fecha de conciliación o por fecha del recibo de caja?
2. ¿Las retenciones (retefuente, reteIVA, reteICA) y los descuentos por pronto pago cuentan como recaudo?
3. ¿Los anticipos recibidos cuentan en el mes en que entra el dinero o cuando se aplican a la factura?
4. ¿Cruces con notas crédito o asientos manuales cuentan alguna vez como recaudo? (por ejemplo, compensaciones con proveedor que también es cliente)
5. Atribución: ¿por ejecutivo del cliente en la fecha del recaudo (A) o por ejecutivo de la factura (B)?
6. ¿Qué pasa con un mes cerrado cuando SAP anula un recibo de ese mes? ¿Se ajusta el mes siguiente o se reabre?
7. ¿Hay clientes en moneda extranjera? ¿El presupuesto es en pesos?
8. ¿Qué cuentas contables son cartera? (clientes nacionales, exterior, anticipos, deudores varios)
9. ¿El presupuesto es solo mensual por ejecutivo o también por cliente o por línea?
10. ¿Quién aprueba ajustes al presupuesto y desde qué monto?

Datos y accesos:

11. ~~El texto SQL de las dos vistas.~~ Recibido el 2026-12-03.
12. Usuario HANA de solo lectura, o acceso al Service Layer.
13. Aprobación para crear en HANA las vistas nuevas del punto 7 (`*-app.sql`) y para leer `ACRD`.
14. Un mes ya cerrado con su recaudo oficial, para cuadrar contra el sistema.
15. Números de documento reales de cada caso de la Fase 2.

## 12. Fase 2: consultas para validar con datos reales

Todas son de solo lectura y se corren en HANA Studio sobre el esquema de la compañía. Las que usan `VW_CARTERA_PENDIENTE_RECAUDO` o `VW_MOVIMIENTOS_RECAUDO` suponen que las vistas existen con ese nombre. Si están guardadas como consulta y no como vista, se pega el SQL original como subconsulta en el `FROM`.

**Q1. Unicidad de `(ReconNum, ClaveUnica)` en la Vista 2.** Esperado: cero filas.

```sql
SELECT "ReconNum", "ClaveUnica", COUNT(*) AS veces
FROM VW_MOVIMIENTOS_RECAUDO
GROUP BY "ReconNum", "ClaveUnica"
HAVING COUNT(*) > 1;
```

**Q2. Conciliaciones que no suman cero.** Con el signo ya confirmado, una conciliación que no da cero tiene líneas que no son de clientes (compensación con proveedor) o de otro cliente. Sirve para dimensionar el hallazgo 8.

```sql
SELECT "ReconNum", SUM("ValorRecaudado") AS neto, COUNT(*) AS lineas,
       MAX("EsRecibo") AS es_recibo
FROM VW_MOVIMIENTOS_RECAUDO
GROUP BY "ReconNum"
HAVING ABS(SUM("ValorRecaudado")) > 1
ORDER BY ABS(SUM("ValorRecaudado")) DESC;
```

**Q3. Composición de las conciliaciones con recibo.** ¿Cuántas mezclan recibo con notas crédito, asientos o anticipos?

```sql
SELECT tipos, COUNT(*) AS conciliaciones, SUM(lado_recibo) AS recaudo
FROM (
    SELECT "ReconNum",
           STRING_AGG(TO_VARCHAR("ObjType"), ',' ORDER BY "ObjType") AS tipos,
           SUM(lado_recibo) AS lado_recibo
    FROM (
        SELECT "ReconNum", "ObjType",
               SUM(CASE WHEN "ObjType" = 24 AND "ValorRecaudado" < 0
                        THEN -"ValorRecaudado" ELSE 0 END) AS lado_recibo
        FROM VW_MOVIMIENTOS_RECAUDO
        WHERE "EsRecibo" = 'Y'
        GROUP BY "ReconNum", "ObjType"
    )
    GROUP BY "ReconNum"
)
GROUP BY tipos
ORDER BY conciliaciones DESC;
```

**Q4. `ObjType` contra `SrcObjTyp`** (hallazgo 10). Esperado: cero filas.

```sql
SELECT R."ReconNum", R."LineSeq", R."SrcObjTyp", T."TransType"
FROM "ITR1" R
INNER JOIN "JDT1" T ON T."TransId" = R."TransId" AND T."Line_ID" = R."TransRowId"
WHERE R."SrcObjTyp" <> CAST(T."TransType" AS NVARCHAR(20));
```

**Q5. Recibos anulados que siguen en una conciliación vigente** (hallazgo 12). Si devuelve filas, se confirma el riesgo y `TipoConciliacion` muestra qué tipo usa SAP para la anulación.

```sql
SELECT R."ReconNum", O."ReconType", O."ReconDate",
       T."TransId", T."Line_ID", (T."Debit" - T."Credit") AS importe_linea,
       R."ReconSum", RC."DocNum", RC."DocDate"
FROM "ITR1" R
INNER JOIN "OITR" O  ON O."ReconNum" = R."ReconNum" AND O."Canceled" = 'N'
INNER JOIN "JDT1" T  ON T."TransId"  = R."TransId"  AND T."Line_ID" = R."TransRowId"
INNER JOIN "ORCT" RC ON T."TransType" = 24 AND RC."DocEntry" = T."CreatedBy"
WHERE RC."Canceled" = 'Y'
ORDER BY RC."DocNum", R."ReconNum";
```

**Q6. Tipos de conciliación con recibo.** Muestra qué valores de `ReconType` existen en esta base y cuánto pesa cada uno.

```sql
SELECT O."ReconType", O."Canceled", COUNT(DISTINCT O."ReconNum") AS conciliaciones
FROM "OITR" O
WHERE EXISTS (SELECT 1 FROM "ITR1" X
              WHERE X."ReconNum" = O."ReconNum" AND X."SrcObjTyp" = '24')
GROUP BY O."ReconType", O."Canceled"
ORDER BY 1, 2;
```

**Q7. Recibos aplicados en varias conciliaciones contra su importe** (regla R5). Si `aplicado > importe`, hay algo que la regla tiene que atrapar.

```sql
SELECT V."ClaveUnica", COUNT(DISTINCT V."ReconNum") AS conciliaciones,
       SUM(-V."ValorRecaudado") AS aplicado,
       MAX(T."Credit" - T."Debit") AS importe
FROM VW_MOVIMIENTOS_RECAUDO V
INNER JOIN "JDT1" T
        ON CAST(T."TransId" AS NVARCHAR(20)) || '-' || CAST(T."Line_ID" AS NVARCHAR(10)) = V."ClaveUnica"
WHERE V."ObjType" = 24 AND V."ValorRecaudado" < 0
GROUP BY V."ClaveUnica"
HAVING COUNT(DISTINCT V."ReconNum") > 1
ORDER BY aplicado - importe DESC;
```

**Q8. Fecha del recibo contra fecha de conciliación** (pregunta 1 de finanzas). Cuánto recaudo cambiaría de mes según la regla.

```sql
SELECT YEAR(RC."DocDate") AS anio_recibo, MONTH(RC."DocDate") AS mes_recibo,
       YEAR(O."ReconDate") AS anio_concil, MONTH(O."ReconDate") AS mes_concil,
       COUNT(*) AS lineas, SUM(R."ReconSum") AS valor
FROM "ITR1" R
INNER JOIN "OITR" O  ON O."ReconNum" = R."ReconNum" AND O."Canceled" = 'N'
INNER JOIN "JDT1" T  ON T."TransId"  = R."TransId"  AND T."Line_ID" = R."TransRowId"
INNER JOIN "OCRD" C  ON C."CardCode" = T."ShortName" AND C."CardType" = 'C'
INNER JOIN "ORCT" RC ON T."TransType" = 24 AND RC."DocEntry" = T."CreatedBy"
WHERE T."Credit" > 0 AND RC."Canceled" = 'N'
  AND (YEAR(RC."DocDate") <> YEAR(O."ReconDate") OR MONTH(RC."DocDate") <> MONTH(O."ReconDate"))
GROUP BY YEAR(RC."DocDate"), MONTH(RC."DocDate"), YEAR(O."ReconDate"), MONTH(O."ReconDate")
ORDER BY 1, 2, 3, 4;
```

**Q9. Pagos a cuenta sin aplicar.** Dinero que ya entró y que con la regla por fecha de conciliación todavía no cuenta.

```sql
SELECT YEAR("FechaContabilizacion") AS anio, MONTH("FechaContabilizacion") AS mes,
       COUNT(*) AS recibos, SUM(-"SaldoAbierto") AS sin_aplicar
FROM VW_CARTERA_PENDIENTE_RECAUDO
WHERE "ObjType" = 24 AND "SaldoAbierto" < 0
GROUP BY YEAR("FechaContabilizacion"), MONTH("FechaContabilizacion")
ORDER BY 1, 2;
```

**Q10. Documentos con varias líneas en la Vista 1** (hallazgo 2).

```sql
SELECT "ObjType", "DocEntry", MAX("Documento") AS documento, COUNT(*) AS lineas
FROM VW_CARTERA_PENDIENTE_RECAUDO
GROUP BY "ObjType", "DocEntry"
HAVING COUNT(*) > 1;
```

**Q11. Clientes sin ejecutivo** (hallazgo 1).

```sql
SELECT C."SlpCode", V."SlpName", COUNT(*) AS clientes
FROM "OCRD" C
LEFT JOIN "OSLP" V ON V."SlpCode" = C."SlpCode"
WHERE C."CardType" = 'C' AND (C."SlpCode" IS NULL OR C."SlpCode" = -1)
GROUP BY C."SlpCode", V."SlpName";
```

**Q12. Cuentas que aparecen en la cartera** (hallazgo 6 y pregunta 8).

```sql
SELECT T."Account", A."AcctName", COUNT(*) AS lineas,
       SUM(T."BalDueDeb" - T."BalDueCred") AS saldo
FROM "JDT1" T
INNER JOIN "OCRD" C ON C."CardCode" = T."ShortName" AND C."CardType" = 'C'
LEFT  JOIN "OACT" A ON A."AcctCode" = T."Account"
WHERE ROUND(T."BalDueDeb" - T."BalDueCred", 2) <> 0
GROUP BY T."Account", A."AcctName";
```

Con los resultados armamos un caso por escenario, cada uno con su documento real, lo que SAP muestra y lo que el sistema debería contar:

| Caso | Fuente para encontrarlo |
|---|---|
| Factura pagada completa con un recibo | Q3, tipos `13,24` |
| Factura pagada en dos recibos (parcial) | Q3 + factura que sale en dos `ReconNum` |
| Recibo que paga varias facturas | Q3, conciliación con varias líneas 13 |
| Recibo + nota crédito en la misma conciliación | Q3, tipos `13,14,24` |
| Nota crédito contra factura, sin recibo | `EsRecibo = 'N'`, tipos `13,14` |
| Pago a cuenta aplicado después | Q8 |
| Pago a cuenta aplicado por partes | Q7 |
| Anticipo | Q3, tipos con 203 |
| Recibo anulado | Q5 |
| Recibo con retenciones | Recibo real que finanzas identifique |

Esos casos se vuelven pruebas automáticas del `CollectionClassifier` antes de pasar al cálculo definitivo.

## 13. Siguiente paso

1. Correr Q1 a Q12 y compartir los resultados (o una muestra si son muy grandes).
2. Respuestas de finanzas a las preguntas 1 a 10.
3. Aprobar o ajustar las vistas `*-app.sql`. Hasta que existan, la regla R4 (recibos anulados) no se puede aplicar.
4. Con eso armo los casos de la Fase 2, cierro la regla de recaudo v1 y paso a la Fase 3.
