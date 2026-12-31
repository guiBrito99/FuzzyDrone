import numpy as np
import skfuzzy as fuzz
from skfuzzy import control as ctrl


class FuzzyVelocidadeController:
    """
    Controlador Fuzzy V1 (parsimonia): controla apenas o empuxo frontal (thrust)
    para levar e manter a velocidade longitudinal (vx) no valor alvo.
    """

    def __init__(self):
        erro_vel = ctrl.Antecedent(np.arange(-15.0, 15.1, 0.2), "erro_vel")
        thrust = ctrl.Consequent(np.arange(0.0, 10.1, 0.1), "thrust")

        # Conjuntos de entrada: erro_vel = alvo - vx (m/s)
        erro_vel["muito_rapido"]  = fuzz.trapmf(erro_vel.universe, [-15.0, -15.0, -5.0, -2.0])
        erro_vel["rapido"]        = fuzz.trimf(erro_vel.universe, [-3.5, -1.5, 0.0])
        erro_vel["no_alvo"]       = fuzz.trimf(erro_vel.universe, [-1.2, 0.0, 1.2])
        erro_vel["devagar"]       = fuzz.trimf(erro_vel.universe, [0.0, 2.5, 5.5])
        erro_vel["muito_devagar"] = fuzz.trapmf(erro_vel.universe, [3.5, 6.0, 15.0, 15.0])

        # Conjuntos de saida: empuxo frontal em Newtons
        thrust["zero"]     = fuzz.trimf(thrust.universe, [0.0, 0.0, 1.0])
        thrust["baixo"]    = fuzz.trimf(thrust.universe, [0.5, 1.8, 3.0])
        thrust["cruzeiro"] = fuzz.trimf(thrust.universe, [2.0, 3.0, 4.2])
        thrust["medio"]    = fuzz.trimf(thrust.universe, [3.5, 5.5, 7.5])
        thrust["alto"]     = fuzz.trimf(thrust.universe, [6.5, 9.0, 10.0])

        rules = [
            ctrl.Rule(erro_vel["muito_rapido"],  thrust["zero"]),
            ctrl.Rule(erro_vel["rapido"],        thrust["baixo"]),
            ctrl.Rule(erro_vel["no_alvo"],       thrust["cruzeiro"]),
            ctrl.Rule(erro_vel["devagar"],       thrust["medio"]),
            ctrl.Rule(erro_vel["muito_devagar"], thrust["alto"]),
        ]

        self._system = ctrl.ControlSystem(rules)
        self._sim = ctrl.ControlSystemSimulation(self._system)

    def compute(self, target_speed: float, current_speed: float) -> float:
        erro = float(target_speed) - float(current_speed)
        erro_clipped = max(-15.0, min(15.0, erro))
        self._sim.input["erro_vel"] = erro_clipped
        self._sim.compute()
        out = float(self._sim.output["thrust"])
        return max(0.0, min(10.0, round(out, 4)))