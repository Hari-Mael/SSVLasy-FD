export const MORSE_TABLE: Readonly<Record<string, string>> = {
  A: ".-", B: "-...", C: "-.-.", D: "-..", E: ".", F: "..-.", G: "--.", H: "....", I: "..",
  J: ".---", K: "-.-", L: ".-..", M: "--", N: "-.", O: "---", P: ".--.", Q: "--.-", R: ".-.",
  S: "...", T: "-", U: "..-", V: "...-", W: ".--", X: "-..-", Y: "-.--", Z: "--..",
};

export const OTAN_TABLE: Readonly<Record<string, string>> = {
  A: "Alpha", B: "Bravo", C: "Charlie", D: "Delta", E: "Echo", F: "Fox", G: "Golf",
  H: "Hotel", I: "India", J: "Juliette", K: "Kilo", L: "Lima", M: "Mike", N: "November",
  O: "Oscar", P: "Papa", Q: "Québec", R: "Roméo", S: "Sierra", T: "Tango", U: "Uniforme",
  V: "Victor", W: "Whisky", X: "X-Ray", Y: "Yankee", Z: "Zulu",
};

export const CODE_Q_TABLE: Readonly<Record<string, string>> = {
  QRA: "Trano", QRB: "Elanelana", QRD: "Mandeha", QRE: "Ora nahatongavana", QRG: "Onjampeo",
  QRI: "Feo", QRJ: "Voaray tsara ve ?", QRL: "Sahirana", QRM: "Brouillage", QRN: "Orana",
  QRO: "Mafy tsara", QRP: "Kely", QRQ: "Miteny haingana", QRR: "Anaran'ny station",
  QRRR: "SOS vonjy", QRS: "Miteny miadana", QRV: "Vonona", QRW: "Afaka miantso",
  QRX: "Mijanona kely", QRZ: "Anarana", QSA: "Signal", QSJ: "Vola", QSK: "Afaka manohy ve",
  QSL: "Confirmation", QSO: "Resaka", QSP: "Hafatra", QSY: "Mifindra fantsona", QTH: "Toerana",
  QTR: "Ora", QRT: "Tapitra", QRU: "Tsy misy tenenina",
};

export const CHIFFRE_TABLE: Readonly<Record<string, string>> = {
  "99": "QSY", "813": "Zava-pisotro", "51": "Miarahaba", "73": "Am-pirahalahiana",
  "144": "Matory", "1042": "Loza", "318": "WC", "1043": "Embouteillage", "88": "Oroka",
  "600": "Telefaonina", "10": "Soava-dia",
};

export const LOHATENY_TABLE: Readonly<Record<string, string>> = {
  AMI: "A", MAIZ: "B", IA: "D", MNF: "E", JRD: "F", AM: "G", M2A: "H", DL2H: "I", RTZ: "J",
  R2T: "K", ENV: "L", JODI: "M", MNM: "N", ORT: "O", AH: "P", ARV: "R", HSV: "S", NFRI: "T",
  MA2I: "V", "2TI": "Y", DA: "Z",
};
