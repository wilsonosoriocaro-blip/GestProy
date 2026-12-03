-- VW_MOVIMIENTOS_RECAUDO_APP  (PROPUESTA, pendiente de aprobación)
--
-- Vista nueva para la aplicación. La original (vista-2-movimientos-recaudo.sql)
-- se deja intacta.
--
-- Cambios frente a la original, todos de solo lectura:
--   [1] "LineSeq": llave real de ITR1 junto con ReconNum.
--   [2] Se quita el filtro O."Canceled" = 'N' y se expone el estado. Así una
--       conciliación anulada después de sincronizada llega como cambio de
--       estado y no como una fila que desaparece.
--   [3] "TipoConciliacion" (OITR.ReconType) y "FechaCreacionConciliacion"
--       (OITR.CreateDate): clasificar y cargar de forma incremental.
--   [4] Datos del recibo de caja cuando la línea es TransType 24: número,
--       fecha real del dinero y si el recibo está anulado.
--   [5] "ImporteLinea" (Debit - Credit): tope para no contar más de lo que
--       vale la línea cuando se concilia por partes.
--   [6] "ValorConciliado" sin signo e "IsCredit": controlar el signo calculado.
--   [7] "Cuenta" de la línea y "SlpCodeActual" (solo control, no atribución).
-- ValorRecaudado y EsRecibo se calculan exactamente igual que en la original.

SELECT
    CAST(T."TransId" AS NVARCHAR(20)) || '-' ||
    CAST(T."Line_ID" AS NVARCHAR(10))                  AS "ClaveUnica",
    R."ReconNum",
    R."LineSeq",                                                           -- [1]
    O."ReconDate"                                      AS "FechaRecaudo",
    O."CreateDate"                                     AS "FechaCreacionConciliacion", -- [3]
    O."ReconType"                                      AS "TipoConciliacion",          -- [3]
    O."Canceled"                                       AS "ConciliacionAnulada",       -- [2]
    C."CardCode"                                       AS "CodigoSN",
    C."SlpCode"                                        AS "SlpCodeActual",             -- [7]
    T."TransType"                                      AS "ObjType",
    T."CreatedBy"                                      AS "DocEntry",
    T."Account"                                        AS "Cuenta",                    -- [7]
    (T."Debit" - T."Credit")                           AS "ImporteLinea",              -- [5]
    R."ReconSum"                                       AS "ValorConciliado",           -- [6]
    R."IsCredit",                                                          -- [6]
    CASE WHEN (T."Debit" - T."Credit") >= 0
         THEN  ABS(R."ReconSum")
         ELSE -ABS(R."ReconSum")
    END                                                AS "ValorRecaudado",
    CASE WHEN EXISTS (SELECT 1
                      FROM "ITR1" X
                      WHERE X."ReconNum"  = R."ReconNum"
                        AND X."SrcObjTyp" = '24')
         THEN 'Y' ELSE 'N'
    END                                                AS "EsRecibo",
    RC."DocNum"                                        AS "NumeroRecibo",              -- [4]
    RC."DocDate"                                       AS "FechaRecibo",               -- [4]
    RC."Canceled"                                      AS "ReciboAnulado"              -- [4]
FROM "ITR1" R
INNER JOIN "OITR" O ON O."ReconNum" = R."ReconNum"                        -- [2] sin filtro
INNER JOIN "JDT1" T ON T."TransId"  = R."TransId"
                   AND T."Line_ID"  = R."TransRowId"
INNER JOIN "OCRD" C ON C."CardCode" = T."ShortName"
                   AND C."CardType" = 'C'
LEFT  JOIN "ORCT" RC ON T."TransType" = 24 AND RC."DocEntry" = T."CreatedBy";       -- [4]
