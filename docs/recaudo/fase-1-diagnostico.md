# Control de Presupuesto de Recaudo: Fase 1, diagnóstico de las vistas SAP

Estado: propuesta para revisión. No hay código todavía.

## 0. Antes de empezar: lo que falta

**El texto SQL de las dos vistas no llegó.** Solo tengo la lista de campos y las reglas descritas. Este diagnóstico se apoya en eso y en cómo funcionan las tablas estándar de SAP Business One (`JDT1`, `OITR`, `ITR1`, `ORCT`, `OCRD`, `OSLP`). Donde digo "probablemente" es porque necesito ver el SQL para confirmarlo. Con el SQL en mano reviso este documento antes de la Fase 2.

Supuestos que hay que confirmar con el SQL:

| Campo | Lo que asumo |
|---|---|
| Vista 1 `SaldoAbierto` | `JDT1.BalDueDeb - JDT1.BalDueCred` de la línea del cliente |
| Vista 1 `ImporteOriginal` | `JDT1.Debit - JDT1.Credit` |
| Vista 1 `EjecutivoComercial` | `OSLP.SlpName` vía `OCRD.SlpCode` (ejecutivo **actual** del cliente, no el del documento) |
| Vista 2 origen | `ITR1` (líneas de conciliación) unida a `OITR` (cabecera) |
| Vista 2 `ClaveUnica` | `ITR1.TransId || '-' || ITR1.TransRowId` |
| Vista 2 `FechaRecaudo` | `OITR.ReconDate` |
| Vista 2 `ValorRecaudado` | `ITR1.ReconSum` con signo según `ITR1.IsCredit` |
| Vista 2 `EsRecibo` | `Y` si alguna línea de la misma `ReconNum` tiene `SrcObjTyp = 24` |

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

`SemanaSugerida`: la respetamos tal cual llega. Para saber qué pasa con documentos cuya fecha estimada cae fuera del mes en curso (vencidos de meses anteriores, o del mes siguiente) necesito ver el SQL. Más adelante conviene pasar esa regla a PHP para que un análisis de un mes pasado sea reproducible. Mientras tanto guardamos el valor que entregó SAP junto con la fecha de sincronización.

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
| Pago a cuenta conciliado después | Línea 24 en una conciliación con fecha posterior al pago | Sí, pero la fecha de entrada del dinero es otra (ver 4) |
| Un pago a cuenta conciliado en varias partes | La misma `ClaveUnica` del recibo en varias `ReconNum` | Sí, una vez por conciliación, sin pasarse del valor del recibo |
| Nota crédito contra factura | Líneas 14 y 13, `EsRecibo = N` | No |
| Asiento manual contra factura | Líneas 30 y 13, `EsRecibo = N` | No, salvo que finanzas diga otra cosa |
| Recibo + nota crédito + factura en la misma conciliación | Líneas 24, 14 y 13, `EsRecibo = Y` | Solo la parte de la línea 24 |
| Anticipo (factura de anticipo 203) | Recibo contra 203, luego 203 contra 13 | El recibo sí; la segunda conciliación no |
| Anulación del recibo | La conciliación original queda `Canceled = 'Y'` y sale de la vista; aparece una nueva entre el recibo y el asiento de anulación | No. Y la nueva tiene línea 24, así que `EsRecibo = Y`. Peligro |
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

Llave de la Vista 2: `(ReconNum, ClaveUnica)`, verificando en la Fase 2 que no haya repetidos. La llave real de SAP es `ITR1 (ReconNum, LineSeq)`. Si se puede, propongo agregar `LineSeq` a la vista y usar esa.

## 4. ¿Cómo identificar correctamente el recaudo?

Regla propuesta, versión 1, para validar con datos reales en la Fase 2:

> El recaudo de un período es la suma de `ABS(ValorRecaudado)` de las líneas de la Vista 2 con `ObjType = 24` (lado del recibo, crédito al cliente), en conciliaciones vigentes, que no sean conciliaciones de anulación, con fecha de referencia dentro del período.

Además:

1. Se cuenta la línea del recibo, no la de la factura. Así un recibo que paga 10 facturas cuenta una vez.
2. Se excluyen conciliaciones sin línea 24 (`EsRecibo = N`): notas crédito, asientos, compensaciones.
3. Se excluyen conciliaciones de anulación. Para eso necesito `OITR.ReconType` o la marca de anulación del recibo (`ORCT.Canceled`).
4. Por cada recibo, la suma de lo contado en todas sus conciliaciones no puede pasar del valor del recibo. Si pasa, se marca para revisión y no entra al indicador.
5. Cada valor contado queda guardado con la regla que lo incluyó y su versión. Cada valor excluido queda con el motivo. Desde el dashboard se llega hasta la línea SAP.

Dos decisiones de negocio que cambian el número:

- **Fecha del recaudo.** La regla base usa `FechaRecaudo` (fecha de conciliación). Pero un pago a cuenta que entra el 28 de marzo y se concilia el 3 de abril quedaría en abril. La fecha del dinero es `ORCT.DocDate`, que la vista no trae. Hay que elegir: fecha de conciliación (lo que pide el documento hoy) o fecha del recibo.
- **Retenciones y descuentos.** ¿El recaudo es el bruto aplicado a la factura o el neto que entró al banco?

## 5. Riesgos de duplicidad o doble conteo

| Riesgo | Causa | Control |
|---|---|---|
| Doble conteo factura + recibo | Sumar todas las líneas de una conciliación con `EsRecibo = Y` | Solo contar líneas `ObjType = 24` |
| Recaudo neto en cero | Sumar `ValorRecaudado` con signo | Contar solo el lado del recibo, en valor absoluto |
| Mismo recibo en varias conciliaciones | Pago a cuenta aplicado por partes | Llave `(ReconNum, ClaveUnica)` y tope por recibo |
| Recaudo inflado por anulaciones | La conciliación de anulación tiene línea 24 | Excluir por `ReconType` o por recibo anulado |
| Recaudos que "desaparecen" | La vista filtra `Canceled = 'N'`; la conciliación anulada ya no sale | La sincronización detecta faltantes y los marca anulados, sin borrar |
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

Todo esto son propuestas de cambio a las vistas. No toco nada hasta que se aprueben. Ninguna escribe en SAP, solo agregan columnas de lectura.

**Vista 2:**

| Campo | Origen | Para qué |
|---|---|---|
| `LineSeq` | `ITR1.LineSeq` | Llave real de la línea de conciliación |
| `IsCredit` | `ITR1.IsCredit` | Saber el lado sin depender del signo calculado |
| `ReconSum` sin signo | `ITR1.ReconSum` | Validar el signo de `ValorRecaudado` |
| `ReconType` | `OITR.ReconType` | Excluir anulaciones y clasificar |
| `Canceled`, `CancelAbs` | `OITR` | Quitar el filtro `Canceled = 'N'` y traer el estado. Así la anulación se ve, no se infiere |
| `CreateDate` de la conciliación | `OITR.CreateDate` | Marca de agua para la carga incremental |
| `FechaDocumento` | `ORCT.DocDate` para líneas 24 | Fecha real del dinero |
| `ReciboAnulado` | `ORCT.Canceled` | Excluir recibos anulados |
| `SlpCode` | `OCRD.SlpCode` | Solo como dato de control, no para atribuir |
| Cuenta contable | `ITR1.Account` o `JDT1.Account` | Separar cartera, anticipos y otras cuentas asociadas |
| `WTSum`, `CashDisSum` | `ITR1` | Si se decide que el recaudo es neto |

**Vista 1:**

| Campo | Origen | Para qué |
|---|---|---|
| `SlpCode` | `OCRD.SlpCode` | Llave numérica del ejecutivo |
| `SlpCode` del documento | `OINV/ORIN/ODPI.SlpCode` | Solo si se elige la atribución B |
| Cuenta contable | `JDT1.Account` | Saber si es cartera, anticipo u otra cuenta |
| Moneda y saldo en moneda extranjera | `JDT1.FCCurrency`, `BalFcDeb - BalFcCred` | Si hay clientes en USD |

**Vistas nuevas pequeñas:**

- Ejecutivos: `OSLP (SlpCode, SlpName, Active)`.
- Clientes: `OCRD (CardCode, CardName, SlpCode, CardType, frozenFor)` filtrado a clientes.
- Historial de ejecutivo: `ACRD (CardCode, SlpCode, UpdateDate, LogInstanc)`.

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

11. El texto SQL de las dos vistas.
12. Usuario HANA de solo lectura, o acceso al Service Layer.
13. Autorización para agregar los campos del punto 7 y para leer `ACRD`.
14. Un mes ya cerrado con su recaudo oficial, para cuadrar contra el sistema.
15. Números de documento reales de cada caso de la Fase 2.

## 12. Fase 2: consultas para validar con datos reales

Estas consultas son solo de lectura. Los nombres de columna de las tablas base hay que confirmarlos contra la versión de SAP instalada.

Unicidad de la llave propuesta en la Vista 2:

```sql
SELECT "ReconNum", "ClaveUnica", COUNT(*)
FROM VW_MOVIMIENTOS_RECAUDO
GROUP BY "ReconNum", "ClaveUnica"
HAVING COUNT(*) > 1;
```

¿Cada conciliación suma cero? Si no, el signo no es el que asumo:

```sql
SELECT "ReconNum", SUM("ValorRecaudado") AS neto, COUNT(*) AS lineas
FROM VW_MOVIMIENTOS_RECAUDO
GROUP BY "ReconNum"
HAVING ABS(SUM("ValorRecaudado")) > 1;
```

Composición de las conciliaciones con recibo: ¿cuántas mezclan recibo con notas crédito o asientos?

```sql
SELECT "ReconNum",
       STRING_AGG(TO_VARCHAR("ObjType"), ',' ORDER BY "ObjType") AS tipos,
       SUM(CASE WHEN "ObjType" = 24 THEN "ValorRecaudado" END) AS lado_recibo
FROM VW_MOVIMIENTOS_RECAUDO
WHERE "EsRecibo" = 'Y'
GROUP BY "ReconNum";
```

Recibos que aparecen en más de una conciliación (pagos a cuenta aplicados por partes):

```sql
SELECT "ClaveUnica", COUNT(DISTINCT "ReconNum") AS conciliaciones,
       SUM(ABS("ValorRecaudado")) AS aplicado
FROM VW_MOVIMIENTOS_RECAUDO
WHERE "ObjType" = 24
GROUP BY "ClaveUnica"
HAVING COUNT(DISTINCT "ReconNum") > 1;
```

Tipos de conciliación presentes, para identificar las de anulación (tablas base):

```sql
SELECT T0."ReconType", T0."Canceled", COUNT(*)
FROM OITR T0
GROUP BY T0."ReconType", T0."Canceled";
```

Recibos anulados cuya línea 24 sigue en una conciliación vigente:

```sql
SELECT T1."ReconNum", T1."TransId", T1."TransRowId", R."DocNum", R."DocDate"
FROM ITR1 T1
JOIN OITR T0 ON T0."ReconNum" = T1."ReconNum" AND T0."Canceled" = 'N'
JOIN ORCT R ON R."TransId" = T1."TransId"
WHERE T1."SrcObjTyp" = '24' AND R."Canceled" = 'Y';
```

Diferencia entre fecha del recibo y fecha de conciliación (mide el impacto de la pregunta 1):

```sql
SELECT T0."ReconNum", T0."ReconDate", R."DocDate",
       DAYS_BETWEEN(R."DocDate", T0."ReconDate") AS dias, T1."ReconSum"
FROM ITR1 T1
JOIN OITR T0 ON T0."ReconNum" = T1."ReconNum" AND T0."Canceled" = 'N'
JOIN ORCT R ON R."TransId" = T1."TransId"
WHERE T1."SrcObjTyp" = '24'
  AND MONTH(T0."ReconDate") <> MONTH(R."DocDate");
```

Con los resultados armamos un caso por escenario (factura pagada parcial, pagada completa, recibo con varias facturas, nota crédito, conciliación parcial, anulación, anticipo, retención), cada uno con su documento real, lo que SAP muestra y lo que el sistema debería contar. Esos casos se vuelven pruebas automáticas del `CollectionClassifier` antes de pasar al cálculo definitivo.

## 13. Siguiente paso

1. Recibir el SQL de las vistas y ajustar este documento.
2. Respuestas de finanzas a las preguntas 1 a 10.
3. Correr las consultas del punto 12 y armar los casos de la Fase 2.
4. Con eso, cerrar la regla de recaudo v1 y pasar a la Fase 3.
