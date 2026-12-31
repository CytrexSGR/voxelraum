class_name SteerState
extends RefCounted
## What `Steer` remembers between two calls for one ship: whether the obstacle ray found something close ahead on
## the last call (`close`), and for a pilot with `unwedge` set how long the ship has been pressing without moving.
## One per pilot; Steer itself keeps no state (MP8).

## True when the last `Steer.avoid` saw an obstacle within 30 % of the look-ahead distance.
var close := false
## On for the neighbours of the lasting world and the player's own ship: nobody is there to free a miner that hangs on a rock's edge.
var unwedge := false
var still := 0      # calls in a row with thrust and no speed
var freeing := 0    # calls left of the way out
var wedges := 0     # how often this pilot had to free the ship: each time another side, a little further
var anchor := Vector3.INF   # where the ship last got anywhere
var idle := 0       # calls since then, far from the goal
var spot := Vector3.INF     # where the ways out were last counted from
var tries := 0      # ways out taken near `spot`
var lost := false   # none of them helped: whoever flies this order gives it up
