# Curiosity experiment environment template: copy to env.sh and adjust
export AWS_REGION=us-east-1
export AWS_DEFAULT_REGION=us-east-1
export CLUSTER=jwt-pizza-service
export SERVICE=jwt-pizza-service
export BASE=https://pizza-service.jasonpizza-service.click
export ALB_DNS=jwt-pizza-service-1206674722.us-east-1.elb.amazonaws.com
export TG_ARN=arn:aws:elasticloadbalancing:us-east-1:480009779030:targetgroup/jwt-pizza-service/af4cf8419bd72eca
export LOG_GROUP=/ecs/jwt-pizza-service
export REPO=N3ptune/jwt-pizza-service
export WF=ci.yml
export GH=gh   # or the full path, e.g. "/c/Program Files/GitHub CLI/gh.exe"
