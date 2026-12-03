-- VW_CARTERA_PENDIENTE_RECAUDO
-- Versión original entregada por el área usuaria (2026-12-03). No modificar:
-- los cambios propuestos van en vista-1-cartera-pendiente-app.sql.

SELECT
    B."ClaveUnica",
    B."TransId",
    B."Line_ID",
    B."ObjType",
    B."DocEntry",
    B."EjecutivoComercial",                                   -- Excel A
    B."CodigoSN",                                             -- Excel B
    B."NombreSN",                                             -- Excel C
    B."TipoDoc",                                              -- Excel D
    B."Documento",                                            -- Excel E
    B."NumeroReferencia",                                     -- Excel F
    B."FechaContabilizacion",                                 -- Excel G
    B."FechaVencimiento",                                     -- Excel H
    B."FechaEstimadaRecaudo",                                 -- Excel I (vencimiento + 10)
    DAYS_BETWEEN(B."FechaVencimiento", CURRENT_DATE)
                                          AS "DiasVencidos",  -- Excel J (hoy - vencimiento)
    B."ImporteOriginal",                                      -- Excel K
    B."SaldoAbierto",                                         -- Excel L ("Saldo Vencido")
    CASE
        WHEN B."FechaEstimadaRecaudo" < M."IniMes" THEN 'Semana 1'
        WHEN B."FechaEstimadaRecaudo" > M."FinMes" THEN 'Sin Vencer'
        ELSE 'Semana ' || TO_VARCHAR(
                CAST(FLOOR((DAYOFMONTH(B."FechaEstimadaRecaudo")
                            + WEEKDAY(M."IniMes") - 1) / 7) AS INTEGER) + 1)
    END                                   AS "SemanaSugerida" -- Excel Q (sugerencia, ver nota)
FROM
(
    SELECT
        CAST(T."TransId" AS NVARCHAR(20)) || '-' ||
        CAST(T."Line_ID" AS NVARCHAR(10))                       AS "ClaveUnica",
        T."TransId",
        T."Line_ID",
        T."TransType"                                           AS "ObjType",
        T."CreatedBy"                                           AS "DocEntry",
        IFNULL(V."SlpName", 'SIN EJECUTIVO')                    AS "EjecutivoComercial",
        C."CardCode"                                            AS "CodigoSN",
        C."CardName"                                            AS "NombreSN",
        COALESCE(S."SeriesName",
                 CASE T."TransType"
                      WHEN 13 THEN 'Factura'
                      WHEN 14 THEN 'Nota credito'
                      WHEN 24 THEN 'Recibo de caja'
                      WHEN 30 THEN 'Asiento'
                      ELSE 'Saldo inicial'
                 END)                                           AS "TipoDoc",
        CAST(COALESCE(FV."DocNum", NC."DocNum", RC."DocNum", J."Number")
             AS NVARCHAR(20))                                   AS "Documento",
        COALESCE(NULLIF(FV."NumAtCard", ''),
                 NULLIF(NC."NumAtCard", ''),
                 NULLIF(RC."CounterRef", ''),
                 NULLIF(T."Ref1", ''))                          AS "NumeroReferencia",
        T."RefDate"                                             AS "FechaContabilizacion",
        T."DueDate"                                             AS "FechaVencimiento",
        ADD_DAYS(T."DueDate", 10)                               AS "FechaEstimadaRecaudo",
        (T."Debit" - T."Credit")                                AS "ImporteOriginal",
        (T."BalDueDeb" - T."BalDueCred")                        AS "SaldoAbierto"
    FROM "JDT1" T
    INNER JOIN "OJDT" J  ON J."TransId"   = T."TransId"
    INNER JOIN "OCRD" C  ON C."CardCode"  = T."ShortName"
                        AND C."CardType"  = 'C'
    LEFT  JOIN "OSLP" V  ON V."SlpCode"   = C."SlpCode"
    LEFT  JOIN "OINV" FV ON T."TransType" = 13 AND FV."DocEntry" = T."CreatedBy"
    LEFT  JOIN "ORIN" NC ON T."TransType" = 14 AND NC."DocEntry" = T."CreatedBy"
    LEFT  JOIN "ORCT" RC ON T."TransType" = 24 AND RC."DocEntry" = T."CreatedBy"
    LEFT  JOIN "NNM1" S  ON S."ObjectCode" = CAST(T."TransType" AS NVARCHAR(20))
                        AND S."Series"     = COALESCE(FV."Series", NC."Series",
                                                      RC."Series", J."Series")
    WHERE ROUND(T."BalDueDeb" - T."BalDueCred", 2) <> 0
) B
CROSS JOIN
(
    SELECT ADD_DAYS(LAST_DAY(ADD_MONTHS(CURRENT_DATE, -1)), 1) AS "IniMes",
           LAST_DAY(CURRENT_DATE)                              AS "FinMes"
    FROM DUMMY
) M;
