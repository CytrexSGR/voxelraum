class_name Names
## Procedural system names: two syllables and an optional Greek letter (docs/plan-world-1.md).

const FIRST: Array[String] = ["Ka", "Vel", "Or", "Zan", "Mir", "Tal", "Sor", "Ny", "Bra", "Ith", "Dra", "Eri", "Lu",
	"Kep", "Vor", "Hal", "Cas", "Pyr", "Quo", "Rhe", "Sil", "Tor", "Umb", "Wen", "Xan", "Yar", "Zel", "Aer", "Bel", "Cor"]
const SECOND: Array[String] = ["dor", "nis", "thus", "lara", "vex", "mara", "gon", "ria", "tis", "bos", "nar", "lix",
	"dune", "pha", "ros", "kai", "mos", "wyn", "tal", "ven", "dra", "sek", "ion", "lum", "and", "ora", "esh", "ium"]
const GREEK: Array[String] = ["Alpha", "Beta", "Gamma", "Delta", "Epsilon", "Zeta", "Eta", "Theta", "Kappa", "Sigma", "Omega"]


## A name from `name_seed`; the same seed always gives the same name. Uniqueness is the caller's job.
static func system_name(name_seed: int) -> String:
	var rng := RandomNumberGenerator.new()
	rng.seed = name_seed
	var n := FIRST[rng.randi() % FIRST.size()] + SECOND[rng.randi() % SECOND.size()]
	if rng.randf() < 0.35:
		n += " " + GREEK[rng.randi() % GREEK.size()]
	return n
