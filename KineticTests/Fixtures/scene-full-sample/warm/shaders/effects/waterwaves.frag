// Kinetic's own test wave: the layer's picture is pushed sideways along a moving sine.
uniform sampler2D g_Texture0;
uniform float g_Time;
uniform float g_Direction; // {"material":"direction","default":0}
uniform float g_Scale; // {"material":"scale","default":20}
uniform float g_Speed; // {"material":"speed","default":3}
uniform float g_Strength; // {"material":"strength","default":0.1}
varying vec2 v_TexCoord;
void main() {
	vec2 along = vec2(cos(g_Direction), sin(g_Direction));
	float wave = sin(dot(v_TexCoord, along) * g_Scale + g_Time * g_Speed);
	vec2 offset = vec2(-along.y, along.x) * wave * g_Strength * 0.02;
	gl_FragColor = texSample2D(g_Texture0, v_TexCoord + offset);
}
