extends "res://scripts/field_mesh.gd"
## Chapter 4 geometry. Only one half is authored. Mirroring is done after
## tessellation, including the navigation collider and plan-view metadata.

func build(parent: Node3D) -> void:
	slab(rect(-60,-60,88,75), -0.55, -0.54, "pit", "", false, false, "")
	slab(rect(0,0,28,15), -0.45, 0.0, "pvc")
	for is_blue in [false, true]:
		blue = is_blue
		paint = "blue" if blue else "red"
		_perimeter()
		_home()
		_fortress()
		_trapezoid()
		_vantage()
		_highway()
		_central()
		_island()
	finish(parent)

func _perimeter() -> void:
	# Black steel perimeter. Open upper frame keeps the overview readable.
	for segment in [[Vector2(-0.075,-0.15),Vector2(-0.075,15.15),15],
					[Vector2(0,-0.075),Vector2(28,-0.075),28]]:
		var a: Vector2 = segment[0]
		var b: Vector2 = segment[1]
		var axis := (b-a).normalized()
		var length: int = segment[2]
		slab(strip(a,b,0.15), -0.45, 0.48, "dark", "", true, false, "dark")
		slab(strip(a,b,0.15), 0.48, 2.4, "", "", true, false, "")
		slab(strip(a,b,0.06), 2.36, 2.4, "side", "", false)
		for i in range(0, length+1):
			var p := a.lerp(b, float(i)/length)
			if i % 2 == 0 or i == length:
				box(p.x-0.027,p.y-0.027,p.x+0.027,p.y+0.027,0.48,2.36,"dark","",false)
			if i == length:
				continue
			var q := a.lerp(b, float(i+1)/length)
			var color := paint
			if length == 28 and i >= 14:
				color = "red" if blue else "blue"
			slab(strip(p+axis*0.012,q-axis*0.012,0.165), 0.48, 0.493, "side","",false)
			slab(strip(p+axis*0.065,q-axis*0.065,0.085), 0.493, 0.504, color,"",false,false,color)

func _home() -> void:
	var c := F.BASE
	for i in range(-2,3):
		var y := c.y + i * 0.205
		line([Vector2(0,y),Vector2(4.15 if i in [-1,1] else 3.95,y)], 0, 0.067, paint)
	for sign_y in [-1,1]:
		var dy := Vector2(0,sign_y)
		line([c+Vector2(-1.6,0)+dy*0.80,c+Vector2(-1.6,0)+dy*1.12,c+dy*1.98,
			c+Vector2(1.78,0)+dy*0.95,c+Vector2(1.78,0)+dy*0.55], 0, 0.036,"white")
	slab(regular(c,0.925,6,PI/6),0.0,0.09,"steel","wall")
	line(regular(c,0.811,6,PI/6),0.09,0.032,paint,true)
	# Fig. 4-20. The supply boundary is floor tape, not a wall.
	line([Vector2(0,3.2),Vector2(2.6,3.2),Vector2(3.26,2.82)],0,0.042,"white")
	box(0,0.0,0.88,2.34,0,0.185,"steel","wall")
	box(0.07,0.06,0.80,0.78,0.185,0.61,"side")
	box(0.06,0.86,0.43,2.15,0.185,1.28,"dark")
	box(0.43,0.88,0.46,2.13,0.3,1.19,"side","",false)
	for y in [0.89,2.01]:
		box(0.46,y,0.48,y+0.085,0.32,1.2,paint,"",false)
	box(0.35,1.26,0.92,1.76,1.04,1.28,"steel")
	line([Vector2(1.96,1.1),Vector2(2.54,1.1)],0,0.125,"white")
	line([Vector2(2.25,0.81),Vector2(2.25,1.39)],0,0.125,"white")

func _fortress() -> void:
	# Fig. 4-25, viewed along the field. The top is level. The 150 mm
	# elevation is measured at the crown, not at the sloping outer toe.
	var outer := regular(F.FORT,1.216,6)
	var inner := regular(F.FORT,0.653,6)
	outline(outer,"fortress")
	for i in 6:
		var j := (i+1)%6
		var h := 0.150 - F.ground(inner[i].y)
		var h2 := 0.150 - F.ground(inner[j].y)
		slab([F.FORT,inner[i],inner[j]],0,[0.150,h,h2],"top")
		slab([outer[i],outer[j],inner[j],inner[i]], 0, [0,0,h2,h], "slope" if i%2 else "deck")
		var p: Vector2 = F.FORT.lerp(outer[i],1.045)
		var q: Vector2 = F.FORT.lerp(outer[j],1.045)
		line([p,p.lerp(q,0.73)],0,0.03,"white")
	var ring := regular(F.FORT,0.51,6)
	for i in 6:
		var a: Vector2 = ring[i]
		var b: Vector2 = ring[(i+1)%6]
		var points := strip(a.lerp(b,0.08),a.lerp(b,0.92),0.052)
		var h := []
		for p in points:
			h.append(0.154-F.ground(p.y))
		slab(points,0,h,paint,"",false,false,"")

func _trapezoid() -> void:
	# Fig. 4-26. Both accessible edges have a continuous 23° apron.
	var a := Vector2(F.TRAP_X,15.0-4.131)
	var b := a + Vector2(4.586,0)
	var c := Vector2(F.TRAP_X+6.682,15.0-1.140)
	var run := 0.2 / tan(deg_to_rad(23.0))
	var normal := (c-b).normalized().orthogonal()
	var miter := (normal+Vector2.UP)*run/(1.0+normal.dot(Vector2.UP))
	var end := c+Vector2(run/normal.x,0)
	slab([a,b,c,Vector2(F.FAR_START,c.y),Vector2(F.FAR_START,15),Vector2(a.x,15)],0,0.20,"deck","deck")
	slab([a,b,b+miter,a+Vector2.UP*run],0,[0.2,0.2,0,0],"slope","ramp")
	slab([b,c,end,b+miter],0,[0.2,0.2,0,0],"slope","ramp")
	line([Vector2(a.x+0.06,14.93),Vector2(a.x+0.06,a.y+0.06),b+Vector2(-0.03,0.06),
		c+Vector2(-0.03,0.06),Vector2(F.FAR_START,13.92)],0.20,0.046,paint)
	line([Vector2(6.10,14.93),Vector2(12.45,14.93)],0.20,0.046,paint)

func _vantage() -> void:
	# Fig. 4-17. Octagonal inner floor, south and east stair openings.
	var c := F.VANTAGE
	box(0.0,10.15,3.202,13.65,0,0.2,"slope","step")
	var p := [Vector2(-1.2,-0.697),Vector2(-0.697,-1.2),Vector2(0.697,-1.2),Vector2(1.2,-0.697),
		Vector2(1.2,0.697),Vector2(0.697,1.2),Vector2(-0.697,1.2),Vector2(-1.2,0.697)]
	var oct := []
	var inset := []
	for v in p:
		oct.append(c+v)
		inset.append(c+v*0.855)
	slab(oct,0,0.8,"deck","vantage")
	for i in 8:
		if i in [1,3]:
			continue
		slab(strip(oct[i],oct[(i+1)%8],0.15),0.2,1.1,"steel","wall")
	line(inset,0.8,0.045,paint,true)
	for dir in [Vector2.UP,Vector2.RIGHT]:
		var side_axis: Vector2 = dir.orthogonal()
		for i in 2:
			var mid: Vector2 = c + dir*(1.35+0.3*i)
			var h := 0.60 - 0.2*i
			slab(strip(mid-side_axis*0.60,mid+side_axis*0.60,0.30),0,h,"steel","step")
			line([mid+dir*0.12-side_axis*0.6,mid+dir*0.12+side_axis*0.6],h,0.035,"ink")
	box(0.05,13.70,2.15,14.96,0,0.46,"dark","wall")
	box(0.2,13.82,1.87,14.84,0.46,0.54,"side")
	line([Vector2(0.25,14.30),Vector2(1.75,14.30)],0.54,0.07,paint)

func _highway() -> void:
	# Fig. 4-35. The outer road meets the opposite trapezoid, while the
	# inner lane descends on the far side. Do not put a flat slab in the exit.
	var x := F.ROAD_X
	var end := x+3.902
	var start := x+1.50
	var hx := F.HIGHWAY_X
	slab([Vector2(x,0),Vector2(start,0),Vector2(start,2.09),Vector2(end,2.09),
		Vector2(x+3.125,3.801),Vector2(x,3.801)],0,0.2,"deck","deck")
	box(x-0.15,0,x,3.95,0,0.90,"steel","wall")
	box(x,3.801,x+3.125,3.951,0,0.43,"steel","wall")
	box(start,2.09,end,2.24,0.2,0.42,"steel","wall")
	line([Vector2(x+3.10,3.72),Vector2(x+0.09,3.72),Vector2(x+0.09,0.08),Vector2(start,0.08)],0.2,0.045,paint)
	line([Vector2(start-0.06,2.04),Vector2(start-0.06,2.30),Vector2(end-0.13,2.30)],0.20,0.045,paint)

	# Figs. 4-36/37. 240 mm pitch, 70 mm crest. The section is rounded,
	# so an eight-segment cosine profile replaces the old rectangular bars.
	outline(rect(start,0,end,2.09),"road")
	var px := start
	while px < end - 0.0001:
		var nx := minf(end,px+0.03)
		var left := 0.235-0.035*cos(TAU*(px-start)/0.24)
		var right := 0.235-0.035*cos(TAU*(nx-start)/0.24)
		var v0 := Vector3(px,0,left)
		var v1 := Vector3(nx,0,right)
		var v2 := Vector3(nx,2.09,right)
		var v3 := Vector3(px,2.09,left)
		_face([v0,v3,v2,v1],"rubber",true)
		_face([v0,v1,Vector3(nx,0,0),Vector3(px,0,0)],"side",true)
		px = nx

	slab(rect(end,0,F.FAR_START,2.09),0,0.20,"deck","deck")
	slab(rect(F.FAR_START,0,28-F.FAR_START,1.14),0,0.2,"deck","deck")
	slab(rect(F.FAR_START,1.14,F.NEAR_END,2.09),0,0.2,"deck","deck")
	line([Vector2(end,0.07),Vector2(F.FAR_START,0.07)],0.20,0.044,paint)
	line([Vector2(10.50,1.08),Vector2(F.FAR_START,1.08)],0.20,0.044,paint)
	var exit_x := F.NEAR_END + 0.20/tan(deg_to_rad(11.0))
	slab(rect(F.NEAR_END,1.14,exit_x,2.09),0,[0.2,0,0,0.2],"slope","ramp")
	var mouth := 2.81
	var foot := mouth + 0.20/tan(deg_to_rad(15.0))
	slab(rect(hx-0.4,2.09,hx+0.4,mouth),0,0.20,"deck","deck")
	slab(rect(hx-0.4,mouth,hx+0.4,foot),0,[0.2,0.2,0,0],"slope","ramp")
	line([Vector2(hx-0.37,1.23),Vector2(hx+0.37,1.23)],0.2,0.04,"white")
	line([Vector2(hx-0.37,foot+0.05),Vector2(hx+0.37,foot+0.05)],0.0,0.04,"white")
	# Mark the adjacent 200 mm step on both levels.
	for s: float in [-1,1]:
		var z := 0.2 if s < 0 else 0.0
		var yr := 2.09+s*0.67
		line([Vector2(end+0.08,2.09+s*0.06),Vector2(end+0.08,yr),Vector2(hx-0.66,yr),Vector2(hx-0.66,2.09+s*0.06)],z,0.037,"white")
		line([Vector2(end+0.47,yr-s*0.29),Vector2(end+0.62,yr-s*0.29),Vector2(end+0.62,yr-s*0.19)],z,0.074,"white")
	# Continuous low rails either side of the two parallel bridges.
	box(F.FAR_START,0,F.FAR_START+2.90,0.17,0.2,0.395,"steel","wall")
	box(F.FAR_START,0.97,F.NEAR_END,1.14,0.2,0.395,"steel","wall")
	box(F.NEAR_X-1.50,1.94,F.NEAR_END,2.09,0.2,0.395,"steel","wall")
	for portal in F.PORTALS:
		_portal(portal)

func _portal(t: Dictionary) -> void:
	var axis: Vector2 = t.across
	var along := axis.orthogonal()
	var p: Vector2 = t.p
	var soffit: float = 0.2 + t.gap
	var rim: float = soffit + t.cap
	var depth: float = t.depth
	for s: float in [-1,1]:
		var edge := p+axis*s*0.45
		slab(strip(edge-along*depth*0.5,edge+along*depth*0.5,0.10),0.20,rim,"steel","wall")
		var tip := p+along*s*0.51
		if t.id == "highway" and tip.y > 2.81:
			continue
		line([tip+axis*0.11+along*s*0.1,tip,tip-axis*0.11+along*s*0.1],0.2,0.072,"white")
		if t.id != "highway":
			var mark := p+along*s*1.02
			if t.id == "near" and mark.x > F.NEAR_END:
				continue
			line([mark-axis*0.36,mark+axis*0.36],0.20,0.042,"white")
	slab(strip(p-axis*0.4,p+axis*0.4,depth),soffit,rim,"steel","tunnel",true,true)
	for s: float in [-1,1]:
		var lip := p+along*s*(depth*0.5-0.028)
		line([lip-axis*0.38,lip+axis*0.38],rim,0.025,"ink")

func _central() -> void:
	# Fig. 4-27, south half. 7.740 m across the flats, 10.820 m from
	# ramp toe to ramp toe. The return edge jogs around the outpost.
	var a := 14.0-F.HALF_DECK
	var b := 14.0+F.HALF_DECK
	var y := F.DECK_START
	var left := Vector2(10.63,y)
	var right := Vector2(15.83,y)
	if not blue:
		# Build full merged Red+Blue Central Highland deck once (eliminates internal y=7.5 seam wall!)
		var full_edge := [
			Vector2(a,5.18),Vector2(10.56,4.0),Vector2(10.56,3.26),left,right,Vector2(b,5.48),
			Vector2(b,9.82),Vector2(17.44,11.0),Vector2(17.44,11.74),Vector2(17.37,15.0-y),
			Vector2(12.17,15.0-y),Vector2(a,9.52)
		]
		slab(full_edge,0,0.35,"top","highland")
	slab([Vector2(10.13,F.DECK_EDGE),Vector2(15.34,F.DECK_EDGE),right,left],0,[0.2,0.2,0.35,0.35],"slope","ramp")
	# Western intermediate shelf. Its east counterpart comes from the mirror.
	var x := a-0.15
	var step := [Vector2(x,5.20),Vector2(x-0.8,6.90),Vector2(x-0.8,8.34),
		Vector2(x,9.54),Vector2(a,9.54),Vector2(a,5.20)]
	slab(step,0,0.2,"deck","step")
	# Grounded to z=0.0 (never floating at 0.20!) so low-profile tunnel robots cannot wedge underneath!
	var wall := [Vector2(a,9.54),Vector2(a,5.18),Vector2(10.56,4.0),Vector2(10.56,3.26),left]
	for i in range(wall.size()-1):
		slab(strip(wall[i],wall[i+1],0.15),0.0,0.40,"steel","wall")
	slab(strip(right,Vector2(b,5.48),0.15),0.0,0.40,"steel","wall")
	slab(regular(F.OUTPOST,0.405,8,PI/8),0.35,0.40,"steel","wall")
	line([Vector2(10.32,6.0),Vector2(10.32,5.2),Vector2(10.73,4.15)],0.35,0.05,paint)
	line([Vector2(10.32,9.01),Vector2(10.32,9.43),Vector2(12.25,12.18)],0.35,0.05,paint)
	line([Vector2(10.72,2.91),Vector2(10.95,3.20)],0.35,0.05,paint)
	line([Vector2(11.18,2.91),Vector2(11.83,2.91),Vector2(11.83,3.68),
		Vector2(11.18,5.42),Vector2(11.18,9.1),Vector2(12.54,11.2),Vector2(12.54,12.16)],0.35,0.036,"white")
	_service_mark(Vector2(11.82,3.78))
	_service_mark(Vector2(11.85,10.35))
	line([Vector2(10.19,7.45),Vector2(10.57,7.45)],0.35,0.055,"white")
	line([Vector2(9.18,6.08),Vector2(8.59,6.08),Vector2(8.36,6.31),
		Vector2(8.36,8.69),Vector2(8.59,8.92),Vector2(9.18,8.92)],0.0,0.035,"white")

func _service_mark(c: Vector2) -> void:
	# Split the white guide at a small maintenance pictogram.
	slab(rect(c.x-0.17,c.y-0.27,c.x+0.17,c.y+0.27),0.35,0.355,"top","",false,false,"")
	line([c+Vector2(-0.095,0.2),c+Vector2(0,0.09),c+Vector2(0.095,0.2)],0.356,0.066,"white")
	line([c+Vector2(0,0.1),c-Vector2(0,0.19)],0.356,0.073,"white")
	line([c+Vector2(0.14,-0.17),c+Vector2(0.14,0.06)],0.356,0.037,"white")

func _island() -> void:
	# Figs. 4-28/29. The irregular skirt corners are traced from the plan.
	var center := Vector2(14,7.5)
	var axis := Vector2(1,1).normalized()
	var perp := Vector2(-1,1).normalized()
	var outer := [Vector2(12.0,7.16),Vector2(11.97,8.75),Vector2(12.95,9.72),Vector2(14.82,9.14),Vector2(16.0,7.84)]
	var inner := [Vector2(12.64,7.13),Vector2(12.16,7.56),Vector2(12.16,7.94),Vector2(13.25,8.86),Vector2(15.36,7.87)]
	var h := 0.55
	for i in 4:
		slab([outer[i],outer[i+1],inner[i+1],inner[i]],0.35,[0.35,0.35,h,h],"steel","ramp")
	slab([inner[0],inner[1],inner[2],inner[3],inner[4],center],0.35,h,"steel","highland")
	line(inner,h,0.047,paint)
	if not blue:
		var plinth := strip(center-axis*1.36,center+axis*1.36,0.88)
		var heights := []
		for pt in plinth:
			heights.append(0.65-F.ground(pt.y))
		slab(plinth,0.35,heights,"steel","wall")
	var post := center-axis*1.15
	slab(strip(post-perp*0.10,post+perp*0.10,0.16),0.62,2.85,"","",true,false,"")
