@Pure
func callsUnknown() { mystery(1) }

@Effects(.fs)
func unknownNotCovered() { thirdParty.doThing() }
