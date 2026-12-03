-- VW_MOVIMIENTOS_RECAUDO
-- Versión original entregada por el área usuaria (2026-12-03). No modificar:
-- los cambios propuestos van en vista-2-movimientos-recaudo-app.sql.

SELECT
    CAST(T."TransId" AS NVARCHAR(20)) || '-' ||
    CAST(T."Line_ID" AS NVARCHAR(10))                  AS "ClaveUnica",
    R."ReconNum",
    O."ReconDate"                                      AS "FechaRecaudo",
    C."CardCode"                                       AS "CodigoSN",
    T."TransType"                                      AS "ObjType",
    T."CreatedBy"                                      AS "DocEntry",
    CASE WHEN (T."Debit" - T."Credit") >= 0
         THEN  ABS(R."ReconSum")
         ELSE -ABS(R."ReconSum")
    END                                                AS "ValorRecaudado",
    CASE WHEN EXISTS (SELECT 1
                      FROM "ITR1" X
                      WHERE X."ReconNum"  = R."ReconNum"
                        AND X."SrcObjTyp" = '24')
         THEN 'Y' ELSE 'N'
    END                                                AS "EsRecibo"
FROM "ITR1" R
INNER JOIN "OITR" O ON O."ReconNum" = R."ReconNum"
                   AND O."Canceled" = 'N'
INNER JOIN "JDT1" T ON T."TransId"  = R."TransId"
                   AND T."Line_ID"  = R."TransRowId"
INNER JOIN "OCRD" C ON C."CardCode" = T."ShortName"
                   AND C."CardType" = 'C';
