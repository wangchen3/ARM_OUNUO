IF iCnt <= 0 THEN
	KS_FlyMedian:= 0.0;
	RETURN;
END_IF
FOR i:= 1 TO iCnt-1 DO(*插入排序*)
	rTmp:= pBuf[i];
	j:= i-1;
	WHILE (j >= 0) DO
		IF pBuf[j] > rTmp THEN
			pBuf[j+1]:= pBuf[j];
			j:= j-1;
		ELSE 
			EXIT;
		END_IF
	END_WHILE
	pBuf[j+1]:= rTmp;
END_FOR
IF (iCnt MOD 2) = 1 THEN
	KS_FlyMedian:= pBuf[iCnt/2];
ELSE
	KS_FlyMedian:= (pBuf[iCnt/2-1] + pBuf[iCnt/2]) * 0.5;
END_IF