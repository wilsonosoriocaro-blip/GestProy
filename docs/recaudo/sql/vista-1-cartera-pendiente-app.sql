-- VW_CARTERA_PENDIENTE_RECAUDO_APP  (PROPUESTA, pendiente de aprobación)
--
-- Vista nueva para la aplicación. La original (vista-1-cartera-pendiente.sql)
-- se deja intacta porque alimenta el Excel actual.
--
-- Cambios frente a la original, todos de solo lectura:
--   [1] "SlpCode": llave numérica del ejecutivo. El nombre no sirve de llave.
--   [2] "Cuenta": cuenta contable de la línea, para separar cartera de
--       anticipos u otras cuentas asociadas al cliente.
--   [3] "FechaCorte": la fecha con la que SAP calculó DiasVencidos y
--       SemanaSugerida. Queda en cada fila, no solo en el log de sincronización.
--   [4] Facturas de anticipo (ODPI, 203): hoy caen en 'Saldo inicial' y su
--       Documento sale con el número del asiento.
--   [5] Tipos no contemplados ya no se rotulan 'Saldo inicial' sino
--       'Otro tipo <n>'. -2 es saldo de apertura: CONFIRMAR en la base.
--   [6] "MonedaSN" y "SaldoAbiertoME": solo si hay clientes en moneda extranjera.
-- DiasVencidos y SemanaSugerida se calculan exactamente igual que en la original.

SELECT
    B.*,
    DAYS_BETWEEN(B."FechaVencimiento", CURRENT_DATE)            AS "DiasVencidos",
    CASE
        WHEN B."FechaEstimadaRecaudo" < M."IniMes" THEN 'Semana 1'
        WHEN B."FechaEstimadaRecaudo" > M."FinMes" THEN 'Sin Vencer'
        ELSE 'Semana ' || TO_VARCHAR(
                CAST(FLOOR((DAYOFMONTH(B."FechaEstimadaRecaudo")
                            + WEEKDAY(M."IniMes") - 1) / 7) AS INTEGER) + 1)
    END                                                         AS "SemanaSugerida",
    CURRENT_DATE                                                AS "FechaCorte"        -- [3]
FROM
(
    SELECT
        CAST(T."TransId" AS NVARCHAR(20)) || '-' ||
        CAST(T."Line_ID" AS NVARCHAR(10))                       AS "ClaveUnica",
        T."TransId",
        T."Line_ID",
        T."TransType"                                           AS "ObjType",
        T."CreatedBy"                                           AS "DocEntry",
        C."SlpCode"                                             AS "SlpCode",          -- [1]
        IFNULL(V."SlpName", 'SIN EJECUTIVO')                    AS "EjecutivoComercial",
        C."CardCode"                                            AS "CodigoSN",
        C."CardName"                                            AS "NombreSN",
        T."Account"                                             AS "Cuenta",           -- [2]
        COALESCE(S."SeriesName",
                 CASE T."TransType"
                      WHEN 13  THEN 'Factura'
                      WHEN 14  THEN 'Nota credito'
                      WHEN 24  THEN 'Recibo de caja'
                      WHEN 30  THEN 'Asiento'
                      WHEN 203 THEN 'Factura de anticipo'                              -- [4]
                      WHEN -2  THEN 'Saldo inicial'                                    -- [5]
                      ELSE 'Otro tipo ' || TO_VARCHAR(T."TransType")
                 END)                                           AS "TipoDoc",
        CAST(COALESCE(FV."DocNum", NC."DocNum", RC."DocNum", DP."DocNum", J."Number")
             AS NVARCHAR(20))                                   AS "Documento",
        COALESCE(NULLIF(FV."NumAtCard", ''),
                 NULLIF(NC."NumAtCard", ''),
                 NULLIF(RC."CounterRef", ''),
                 NULLIF(DP."NumAtCard", ''),
                 NULLIF(T."Ref1", ''))                          AS "NumeroReferencia",
        T."RefDate"                                             AS "FechaContabilizacion",
        T."DueDate"                                             AS "FechaVencimiento",
        ADD_DAYS(T."DueDate", 10)                               AS "FechaEstimadaRecaudo",
        (T."Debit" - T."Credit")                                AS "ImporteOriginal",
        (T."BalDueDeb" - T."BalDueCred")                        AS "SaldoAbierto",
        T."FCCurrency"                                          AS "MonedaSN",         -- [6]
        (T."BalFcDeb" - T."BalFcCred")                          AS "SaldoAbiertoME"    -- [6]
    FROM "JDT1" T
    INNER JOIN "OJDT" J  ON J."TransId"   = T."TransId"
    INNER JOIN "OCRD" C  ON C."CardCode"  = T."ShortName"
                        AND C."CardType"  = 'C'
    LEFT  JOIN "OSLP" V  ON V."SlpCode"   = C."SlpCode"
    LEFT  JOIN "OINV" FV ON T."TransType" = 13  AND FV."DocEntry" = T."CreatedBy"
    LEFT  JOIN "ORIN" NC ON T."TransType" = 14  AND NC."DocEntry" = T."CreatedBy"
    LEFT  JOIN "ORCT" RC ON T."TransType" = 24  AND RC."DocEntry" = T."CreatedBy"
    LEFT  JOIN "ODPI" DP ON T."TransType" = 203 AND DP."DocEntry" = T."CreatedBy"   -- [4]
    LEFT  JOIN "NNM1" S  ON S."ObjectCode" = CAST(T."TransType" AS NVARCHAR(20))
                        AND S."Series"     = COALESCE(FV."Series", NC."Series",
                                                      RC."Series", DP."Series", J."Series")
    WHERE ROUND(T."BalDueDeb" - T."BalDueCred", 2) <> 0
) B
CROSS JOIN
(
    SELECT ADD_DAYS(LAST_DAY(ADD_MONTHS(CURRENT_DATE, -1)), 1) AS "IniMes",
           LAST_DAY(CURRENT_DATE)                              AS "FinMes"
    FROM DUMMY
) M;
